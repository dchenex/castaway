package com.dchen.castaway;

import android.graphics.Bitmap;
import android.graphics.BitmapFactory;
import android.os.Handler;
import android.util.Log;
import android.widget.ImageView;
import java.util.concurrent.Semaphore;

/**
 * Reads the photos that come as JPEG files and puts them over the video. The Mac makes them in the size that the
 * device draws in. On a Chromecast with Google TV that is 1080p; larger ones are only shrunk, as a test on it showed.
 */
final class Pictures extends Thread {
    interface Listener {
        /** A photo is up, `took` milliseconds after it came. Called on the main thread. */
        void onDrawn(int id, int width, int height, long took);
    }

    private final ImageView view;
    private final Handler main;
    private final Listener listener;
    private final Semaphore room = new Semaphore(1); // so that photos never pile up in front of a slow screen

    private byte[] next; // guarded by this, like the four below
    private int nextId, latest = Integer.MIN_VALUE, cleared;
    private long nextCame;
    private Bitmap shown; // main thread only

    Pictures(ImageView view, Handler main, Listener listener) {
        super("pictures");
        this.view = view; this.main = main; this.listener = listener;
        view.setScaleType(ImageView.ScaleType.FIT_CENTER); // never changes a picture's shape
    }

    /**
     * If they come faster than they can be shown, as while zooming, only the latest counts. The Mac numbers its
     * photos upwards and sends a better copy under the same number, so a lower one is late and never replaces a newer one.
     */
    synchronized void offer(byte[] file, int id) {
        if (id < latest) { Log.i("Castaway", "photo " + id + " came after " + latest); return; }
        latest = id;
        next = file; nextId = id; nextCame = System.nanoTime();
        notifyAll();
    }

    /** Takes the photo away, also one that is still being read. For the main thread. */
    synchronized void clear() {
        next = null; latest = Integer.MIN_VALUE; cleared++;
        view.setImageDrawable(null);
        if (shown != null) shown.recycle();
        shown = null;
    }

    @Override public void run() {
        try {
            while (true) {
                room.acquire();
                byte[] file;
                int id, before;
                long came;
                synchronized (this) {
                    while (next == null) wait();
                    file = next; id = nextId; came = nextCame; next = null; before = cleared;
                }
                Bitmap photo = null;
                try { photo = BitmapFactory.decodeByteArray(file, 0, file.length); } catch (OutOfMemoryError e) { /* the last one stays */ }
                if (photo == null) { Log.w("Castaway", "a picture could not be read"); room.release(); continue; }
                Bitmap ready = photo;
                main.post(() -> show(ready, id, came, before));
            }
        } catch (InterruptedException e) { /* closing */ }
    }

    private void show(Bitmap photo, int id, long came, int before) {
        room.release();
        synchronized (this) { if (before != cleared) { photo.recycle(); return; } }
        view.setImageBitmap(photo);
        if (shown != null) shown.recycle();
        shown = photo;
        Log.i("Castaway", "photo " + id + ", " + photo.getWidth() + "x" + photo.getHeight());
        listener.onDrawn(id, photo.getWidth(), photo.getHeight(), (System.nanoTime() - came) / 1_000_000);
    }
}
