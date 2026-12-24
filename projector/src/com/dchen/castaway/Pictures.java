package com.dchen.castaway;

import android.graphics.Bitmap;
import android.graphics.BitmapFactory;
import android.graphics.Canvas;
import android.graphics.Color;
import android.graphics.Paint;
import android.graphics.PixelFormat;
import android.graphics.Rect;
import android.util.Log;
import android.view.SurfaceHolder;
import android.view.SurfaceView;
import android.view.View;

/**
 * Draws photos on a 4K layer of their own, above the video. TVs process video, so the same photo often looks
 * brighter and harder there. Whether the device puts this layer on the screen in 4K or shrinks it to the 1080p
 * of its menus is up to the device: see CheckActivity. All methods are for the main thread, except `offer`.
 */
final class Pictures extends Thread implements SurfaceHolder.Callback {
    interface Listener {
        /** A photo is on the screen, `id` having taken this many milliseconds since it came. Called from this thread. */
        void onDrawn(int id, int width, int height, long took);
    }

    static final int WIDTH = 3840, HEIGHT = 2160;
    private static final String TAG = "Castaway";

    private final SurfaceView view;
    private final Listener listener;
    private final Paint smooth = new Paint(Paint.FILTER_BITMAP_FLAG);
    private final Object drawing = new Object(); // held while the surface is in use

    // Guarded by this
    private byte[] next;
    private int nextId;
    private long nextCame;
    private boolean stale;

    private boolean ready; // guarded by `drawing`
    private Bitmap picture; // this thread only

    Pictures(SurfaceView view, Listener listener) {
        super("pictures");
        this.view = view; this.listener = listener;
        view.setZOrderMediaOverlay(true); // above the video, below the menus
        view.getHolder().setFormat(PixelFormat.RGBX_8888); // opaque, so that the video below costs nothing
        view.getHolder().setFixedSize(WIDTH, HEIGHT);
        view.getHolder().addCallback(this);
        view.setVisibility(View.GONE);
    }

    /** Takes a JPEG file. If they come faster than they can be drawn, only the latest counts. */
    synchronized void offer(byte[] file, int id) {
        next = file; nextId = id; nextCame = System.nanoTime();
        notifyAll();
    }

    /** Without the view there is no layer, and the video shows. */
    void show(boolean on) { view.setVisibility(on ? View.VISIBLE : View.GONE); }

    void finish() { interrupt(); }

    @Override public void run() {
        int id = 0;
        long came = 0;
        while (true) {
            byte[] file;
            synchronized (this) {
                try { while (next == null && !stale) wait(); } catch (InterruptedException e) { return; }
                file = next; next = null; stale = false;
                if (file != null) { id = nextId; came = nextCame; }
            }
            if (file != null) read(file);
            if (picture == null || !draw()) continue; // drawn once there is a surface
            Log.i(TAG, "picture " + picture.getWidth() + "x" + picture.getHeight());
            listener.onDrawn(id, picture.getWidth(), picture.getHeight(), (System.nanoTime() - came) / 1_000_000);
        }
    }

    /** Reads into the memory of the last one where it fits, because a 4K photo takes 33 MB. */
    private void read(byte[] file) {
        BitmapFactory.Options options = new BitmapFactory.Options();
        options.inMutable = true;
        options.inBitmap = picture;
        Bitmap now = null;
        try {
            now = BitmapFactory.decodeByteArray(file, 0, file.length, options);
        } catch (IllegalArgumentException e) { // too large for that memory
            options.inBitmap = null;
            picture = null;
            try { now = BitmapFactory.decodeByteArray(file, 0, file.length, options); } catch (OutOfMemoryError full) { Log.w(TAG, "no memory for a 4K picture"); }
        }
        if (now == null) { Log.w(TAG, "a picture could not be read"); return; }
        picture = now;
    }

    private boolean draw() {
        synchronized (drawing) {
            if (!ready) return false;
            Canvas canvas = view.getHolder().getSurface().lockCanvas(null);
            try {
                int w = picture.getWidth(), h = picture.getHeight();
                double scale = Math.min((double) canvas.getWidth() / w, (double) canvas.getHeight() / h); // never changes its shape
                int width = (int) Math.round(w * scale), height = (int) Math.round(h * scale);
                int left = (canvas.getWidth() - width) / 2, top = (canvas.getHeight() - height) / 2;
                if (width < canvas.getWidth() || height < canvas.getHeight()) canvas.drawColor(Color.BLACK);
                canvas.drawBitmap(picture, null, new Rect(left, top, left + width, top + height), scale == 1 ? null : smooth);
            } finally {
                view.getHolder().getSurface().unlockCanvasAndPost(canvas);
            }
            return true;
        }
    }

    @Override public void surfaceCreated(SurfaceHolder holder) {}

    @Override public void surfaceChanged(SurfaceHolder holder, int format, int width, int height) {
        if (width != WIDTH || height != HEIGHT) return; // not the full size yet
        synchronized (drawing) { ready = true; }
        synchronized (this) { stale = true; notifyAll(); }
    }

    @Override public void surfaceDestroyed(SurfaceHolder holder) { synchronized (drawing) { ready = false; } }
}
