package com.dchen.castaway;

import android.graphics.Bitmap;
import android.graphics.BitmapFactory;
import android.graphics.Canvas;
import android.graphics.Color;
import android.graphics.Paint;
import android.graphics.PixelFormat;
import android.graphics.Rect;
import android.media.MediaCodec;
import android.media.MediaFormat;
import android.util.Log;
import android.view.Surface;
import android.view.SurfaceHolder;
import android.view.SurfaceView;
import android.view.View;
import java.io.IOException;
import java.nio.ByteBuffer;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;

/**
 * Shows photos in one of two ways. Usually as a single uncompressed video frame (see RawFrame), because the
 * Chromecast with Google TV shows only video in 4K: the 4K check on it found that what an app draws is shrunk to
 * 1080p. Or drawn on a layer above the video, to compare, and where the video chip refuses the frame.
 */
final class Pictures extends Thread implements SurfaceHolder.Callback {
    /** Called from this thread. */
    interface Listener {
        /** Before the first frame, as in Player.Listener. */
        void onSize(int width, int height, Runnable ready);
        /** The photo needs the layer of its own, see `show`. */
        void onNeedsLayer();
        /** A photo is on the screen, `id` having taken this many milliseconds since it came. */
        void onShown(int id, int width, int height, boolean drawn, long took);
    }

    private static final int WIDTH = RawFrame.WIDTH, HEIGHT = RawFrame.HEIGHT;
    private static final String TAG = "Castaway";

    private final SurfaceView view;
    private final Surface video;
    private final Listener listener;
    private final Paint smooth = new Paint(Paint.FILTER_BITMAP_FLAG);
    private final Object working = new Object(); // held while either surface is in use

    // Guarded by this
    private byte[] next;
    private int nextId;
    private long nextCame;
    private boolean again, drawn, finished;

    // Guarded by `working`
    private boolean on, ready;
    private boolean refused; // the video chip does not take the frames
    private MediaCodec decoder;
    private RawFrame raw;
    private long sent; // frames, for their times
    private Bitmap picture;

    /** `view` is for drawing, `video` the surface that videos play on, which must be free between `offer` and `release`. */
    Pictures(SurfaceView view, Surface video, boolean drawn, Listener listener) {
        super("photos");
        this.view = view; this.video = video; this.drawn = drawn; this.listener = listener;
        view.getHolder().addCallback(this);
        ready = view.getHolder().getSurface().isValid() && view.getHolder().getSurfaceFrame().width() == WIDTH; // still there from last time
    }

    /** Before the view is added to the window. */
    static void prepare(SurfaceView view) {
        view.setZOrderMediaOverlay(true); // above the video, below the menus
        view.getHolder().setFormat(PixelFormat.RGBX_8888);
        view.getHolder().setFixedSize(WIDTH, HEIGHT);
        view.setVisibility(View.GONE);
    }

    /** Takes a JPEG file. If they come faster than they can be shown, only the latest counts. */
    synchronized void offer(byte[] file, int id) {
        if (finished) return;
        next = file; nextId = id; nextCame = System.nanoTime();
        notifyAll();
    }

    /** Changes the way, also for the photo that is showing. */
    synchronized void setDrawn(boolean on) { drawn = on; again = true; notifyAll(); }

    /** Forgets the photo and returns once the video surface is free. What it shows stays until something else is drawn. */
    void release() {
        synchronized (this) { next = null; again = false; }
        synchronized (working) { on = false; closeDecoder(); }
    }

    void finish() {
        synchronized (this) { finished = true; }
        interrupt();
        release();
        view.getHolder().removeCallback(this);
    }

    @Override public void run() {
        int id = 0;
        long came = 0;
        while (true) {
            byte[] file;
            boolean draw;
            synchronized (this) {
                try { while (next == null && !again && !finished) wait(); } catch (InterruptedException e) { return; }
                if (finished) return;
            }
            synchronized (working) {
                synchronized (this) {
                    if (next == null && !again) continue; // released meanwhile
                    file = next; next = null; again = false; draw = drawn;
                    if (file != null) { id = nextId; came = nextCame; }
                }
                try {
                    if (file != null) { read(file); on = true; }
                    if (picture == null || !on) continue;
                    if (!draw && !refused) {
                        try {
                            play();
                        } catch (IOException | RuntimeException | OutOfMemoryError e) {
                            Log.w(TAG, "no uncompressed frames here: " + e);
                            refused = true;
                            closeDecoder();
                        }
                    }
                    draw |= refused;
                    if (draw && !ready) { listener.onNeedsLayer(); continue; } // comes back here once there is one
                    if (draw) draw();
                } catch (InterruptedException e) { return; }
                Log.i(TAG, (draw ? "drew " : "raw frame ") + picture.getWidth() + "x" + picture.getHeight());
                listener.onShown(id, picture.getWidth(), picture.getHeight(), draw, (System.nanoTime() - came) / 1_000_000);
            }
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

    // As a video frame

    private void play() throws IOException, InterruptedException {
        if (raw == null) raw = new RawFrame();
        byte[] frame = raw.of(picture);
        if (decoder == null) openDecoder();
        long mine = sent;
        MediaCodec.BufferInfo info = new MediaCodec.BufferInfo();
        long end = System.nanoTime() + 5_000_000_000L;
        for (int number = 0; ; ) {
            int in = number < 40 ? decoder.dequeueInputBuffer(number == 0 ? 20_000 : 0) : -1;
            if (in >= 0) {
                byte[] data = number == 0 ? frame : RawFrame.same(number);
                ByteBuffer buffer = decoder.getInputBuffer(in);
                buffer.clear();
                if (buffer.capacity() < data.length) throw new IOException("room for only " + buffer.capacity() + " bytes");
                buffer.put(data);
                decoder.queueInputBuffer(in, 0, data.length, sent++ * 33_333, number++ == 0 ? MediaCodec.BUFFER_FLAG_KEY_FRAME : 0);
            }
            int slot = decoder.dequeueOutputBuffer(info, 30_000);
            if (slot == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                CountDownLatch shaped = new CountDownLatch(1);
                listener.onSize(WIDTH, HEIGHT, shaped::countDown);
                shaped.await(2, TimeUnit.SECONDS);
            } else if (slot >= 0) {
                boolean isMine = info.presentationTimeUs >= mine * 33_333;
                decoder.releaseOutputBuffer(slot, isMine);
                if (isMine && number > 1) return; // the next photo must not follow this one directly
            }
            if (System.nanoTime() > end) throw new IOException("no picture came out");
        }
    }

    private void openDecoder() throws IOException {
        String name = Player.decoderFor(WIDTH, HEIGHT);
        if (name == null) throw new IOException("no 4K video chip");
        MediaFormat format = MediaFormat.createVideoFormat(MediaFormat.MIMETYPE_VIDEO_AVC, WIDTH, HEIGHT);
        format.setByteBuffer("csd-0", ByteBuffer.wrap(RawFrame.SPS));
        format.setByteBuffer("csd-1", ByteBuffer.wrap(RawFrame.PPS));
        format.setInteger(MediaFormat.KEY_MAX_INPUT_SIZE, RawFrame.SIZE + 1024);
        decoder = MediaCodec.createByCodecName(name);
        sent = 0;
        decoder.configure(format, video, null, 0);
        decoder.start();
        Log.i(TAG, "decoder " + name + " for photos");
    }

    private void closeDecoder() {
        if (decoder == null) return;
        try { decoder.stop(); } catch (IllegalStateException e) { /* already failed */ }
        decoder.release();
        decoder = null;
    }

    // On a layer of its own

    private void draw() {
        Surface surface = view.getHolder().getSurface();
        Canvas canvas = surface.lockCanvas(null);
        try {
            Rect place = RawFrame.fit(picture.getWidth(), picture.getHeight(), canvas.getWidth(), canvas.getHeight());
            canvas.drawColor(Color.BLACK);
            canvas.drawBitmap(picture, null, place, smooth);
        } finally {
            surface.unlockCanvasAndPost(canvas);
        }
    }

    @Override public void surfaceCreated(SurfaceHolder holder) {}

    @Override public void surfaceChanged(SurfaceHolder holder, int format, int width, int height) {
        if (width != WIDTH || height != HEIGHT) return; // not the full size yet
        synchronized (working) { ready = true; }
        synchronized (this) { again = true; notifyAll(); }
    }

    @Override public void surfaceDestroyed(SurfaceHolder holder) { synchronized (working) { ready = false; } }
}
