package com.dchen.castaway;

import android.app.Activity;
import android.graphics.Bitmap;
import android.graphics.BitmapFactory;
import android.graphics.Canvas;
import android.graphics.Color;
import android.graphics.ImageFormat;
import android.graphics.PixelFormat;
import android.media.Image;
import android.media.ImageWriter;
import android.media.MediaCodec;
import android.media.MediaCodecInfo;
import android.media.MediaCodecList;
import android.media.MediaFormat;
import android.os.Build;
import android.os.Bundle;
import android.util.Log;
import android.view.Gravity;
import android.view.KeyEvent;
import android.view.Surface;
import android.view.SurfaceHolder;
import android.view.SurfaceView;
import android.view.View;
import android.view.WindowManager;
import android.widget.FrameLayout;
import android.widget.ImageView;
import android.widget.TextView;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.nio.ByteBuffer;
import java.util.Arrays;

/**
 * Shows the same 4K test card in five ways, to find out which of them reach the screen in 4K. Android draws
 * menus at 1080p here and does not tell an app what became of a larger picture, so a person has to look:
 * see Tests/cards.py for what the card shows when pixels were lost.
 */
public final class CheckActivity extends Activity implements SurfaceHolder.Callback {
    private static final String TAG = "Castaway";
    private static final int WIDTH = 3840, HEIGHT = 2160;
    private static final String[] WAYS = {"video", "drawn", "drawn as video colors", "JPEG chip", "menus"};

    private FrameLayout root;
    private TextView problem;
    private View card;
    private int page;
    private Thread worker;

    @Override protected void onCreate(Bundle state) {
        super.onCreate(state);
        getWindow().addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
        MainActivity.useSharpestMode(this);
        root = new FrameLayout(this);
        root.setBackgroundColor(Color.BLACK);
        problem = new TextView(this);
        problem.setTextSize(24);
        problem.setTextColor(0xFFEEF2F6);
        problem.setGravity(Gravity.CENTER);
        root.addView(problem, new FrameLayout.LayoutParams(-1, -1));
        setContentView(root);
        show(0);
    }

    @Override public boolean onKeyDown(int key, KeyEvent event) {
        int step = key == KeyEvent.KEYCODE_DPAD_RIGHT || key == KeyEvent.KEYCODE_DPAD_CENTER || key == KeyEvent.KEYCODE_ENTER ? 1
            : key == KeyEvent.KEYCODE_DPAD_LEFT ? WAYS.length - 1 : 0;
        if (step == 0) return super.onKeyDown(key, event);
        if (event.getRepeatCount() == 0) show((page + step) % WAYS.length);
        return true;
    }

    private void show(int next) {
        page = next;
        Log.i(TAG, "check " + (page + 1) + ": " + WAYS[page]);
        if (card != null) root.removeView(card); // ends its surface, and with it the worker
        problem.setText("");
        if (page == 4) { // the known loser, to compare with
            ImageView menus = new ImageView(this);
            menus.setScaleType(ImageView.ScaleType.FIT_CENTER);
            menus.setImageBitmap(read(R.raw.card5));
            card = menus;
        } else {
            SurfaceView layer = new SurfaceView(this);
            if (page == 1) layer.getHolder().setFormat(PixelFormat.RGBX_8888); // opaque, which screens' own layers prefer
            layer.getHolder().setFixedSize(WIDTH, HEIGHT);
            layer.getHolder().addCallback(this);
            card = layer;
        }
        int w = getResources().getDisplayMetrics().widthPixels; // the card is 16:9, whatever the screen is
        int h = getResources().getDisplayMetrics().heightPixels;
        if (w * 9 > h * 16) w = h * 16 / 9; else h = w * 9 / 16;
        root.addView(card, 0, new FrameLayout.LayoutParams(w, h, Gravity.CENTER));
    }

    @Override public void surfaceCreated(SurfaceHolder holder) {}

    @Override public void surfaceChanged(SurfaceHolder holder, int format, int width, int height) {
        if (worker != null || width != WIDTH || height != HEIGHT) return;
        int now = page;
        Surface surface = holder.getSurface();
        worker = new Thread("check") {
            @Override public void run() {
                String failure = null;
                try {
                    if (now == 0) video(surface); else if (now == 1) draw(surface); else if (now == 2) drawAsVideo(surface); else jpeg(surface);
                } catch (IOException | RuntimeException | OutOfMemoryError e) {
                    failure = e.getMessage() == null ? e.toString() : e.getMessage();
                }
                if (failure != null && !isInterrupted()) fail(now, failure);
            }
        };
        worker.start();
    }

    @Override public void surfaceDestroyed(SurfaceHolder holder) {
        if (worker == null) return;
        worker.interrupt();
        try { worker.join(3000); } catch (InterruptedException e) { Thread.currentThread().interrupt(); }
        worker = null;
    }

    private void fail(int which, String failure) {
        Log.i(TAG, "check failed: " + failure);
        runOnUiThread(() -> {
            if (page == which) problem.setText((which + 1) + " of " + WAYS.length + "\n\nNot possible on this device.\n" + failure);
        });
    }

    // The ways

    private void video(Surface surface) throws IOException {
        byte[] clip = bytes(R.raw.card1);
        String name = Player.decoderFor(WIDTH, HEIGHT);
        if (name == null) throw new IOException("No 4K video chip.");
        play(MediaCodec.createByCodecName(name), MediaFormat.MIMETYPE_VIDEO_AVC, clip, surface);
    }

    /** Some video chips also take JPEG files, though Android has no name of its own for that. */
    private void jpeg(Surface surface) throws IOException {
        for (MediaCodecInfo info : new MediaCodecList(MediaCodecList.ALL_CODECS).getCodecInfos()) {
            if (info.isEncoder()) continue;
            for (String type : info.getSupportedTypes()) {
                if (!Arrays.asList("video/mjpeg", "video/x-motion-jpeg", "video/jpeg", "video/x-jpeg").contains(type.toLowerCase())) continue;
                Log.i(TAG, "JPEG decoder " + info.getName() + " for " + type);
                play(MediaCodec.createByCodecName(info.getName()), type, bytes(R.raw.card4), surface);
                return;
            }
        }
        throw new IOException("Its video chip does not take photos.");
    }

    /** Plays a clip of one picture until the first one is out. */
    private void play(MediaCodec codec, String type, byte[] clip, Surface surface) throws IOException {
        try {
            MediaFormat format = MediaFormat.createVideoFormat(type, WIDTH, HEIGHT);
            format.setInteger(MediaFormat.KEY_MAX_INPUT_SIZE, Math.max(4_000_000, clip.length));
            codec.configure(format, surface, null, 0);
            codec.start();
            MediaCodec.BufferInfo info = new MediaCodec.BufferInfo();
            long end = System.nanoTime() + 20_000_000_000L;
            boolean out = false;
            for (int sent = 0; !Thread.currentThread().isInterrupted(); ) {
                int in = sent < 12 ? codec.dequeueInputBuffer(10_000) : -1; // a few, because a chip may hold the first ones back
                if (in >= 0) {
                    ByteBuffer buffer = codec.getInputBuffer(in);
                    buffer.clear();
                    if (buffer.capacity() < clip.length) throw new IOException("The picture is too large for it.");
                    buffer.put(clip);
                    codec.queueInputBuffer(in, 0, clip.length, 66_000L * sent++, MediaCodec.BUFFER_FLAG_KEY_FRAME);
                }
                int slot = codec.dequeueOutputBuffer(info, 10_000);
                if (slot >= 0) {
                    codec.releaseOutputBuffer(slot, true);
                    if (!out) { out = true; Log.i(TAG, "check decoder " + codec.getName() + " gave " + codec.getOutputFormat()); }
                }
                if (out && sent == 12 && slot < 0) break;
                if (!out && System.nanoTime() > end) throw new IOException("No picture came out.");
            }
            if (out) stay();
        } catch (IllegalStateException e) {
            throw new IOException("The video chip refused: " + e.getMessage());
        } finally {
            codec.release();
        }
    }

    private void draw(Surface surface) {
        Bitmap picture = read(R.raw.card2);
        Canvas canvas = surface.lockCanvas(null);
        try { canvas.drawBitmap(picture, 0, 0, null); } finally { surface.unlockCanvasAndPost(canvas); }
        picture.recycle();
        stay();
    }

    /** The picture is up, and stays for as long as what made it lives. */
    private void stay() {
        Log.i(TAG, "check shown");
        try { while (true) Thread.sleep(60_000); } catch (InterruptedException e) { Thread.currentThread().interrupt(); }
    }

    /** The same, in the color format that video uses, which a device may send to its video layer. */
    private void drawAsVideo(Surface surface) throws IOException {
        if (Build.VERSION.SDK_INT < 29) throw new IOException("It needs Android 10.");
        Bitmap picture = read(R.raw.card3);
        try (ImageWriter writer = ImageWriter.newInstance(surface, 2, ImageFormat.YUV_420_888)) {
            Image image = writer.dequeueInputImage();
            Image.Plane[] planes = image.getPlanes();
            int[] row = new int[WIDTH];
            byte[] line = new byte[WIDTH];
            ByteBuffer light = planes[0].getBuffer();
            for (int y = 0; y < HEIGHT; y++) {
                picture.getPixels(row, 0, WIDTH, 0, y, WIDTH, 1);
                for (int x = 0; x < WIDTH; x++) line[x] = (byte) (16 + ((row[x] & 255) * 219 + 127) / 255);
                light.position(y * planes[0].getRowStride());
                light.put(line);
            }
            byte[] gray = new byte[planes[1].getRowStride()];
            Arrays.fill(gray, (byte) 128);
            for (int p = 1; p < 3; p++) {
                ByteBuffer color = planes[p].getBuffer();
                while (color.hasRemaining()) color.put(gray, 0, Math.min(gray.length, color.remaining()));
            }
            writer.queueInputImage(image);
            stay();
        }
        picture.recycle();
    }

    private Bitmap read(int id) {
        BitmapFactory.Options options = new BitmapFactory.Options();
        options.inScaled = false;
        return BitmapFactory.decodeResource(getResources(), id, options);
    }

    private byte[] bytes(int id) throws IOException {
        try (InputStream in = getResources().openRawResource(id)) {
            ByteArrayOutputStream out = new ByteArrayOutputStream();
            byte[] part = new byte[1 << 16];
            for (int n; (n = in.read(part)) > 0; ) out.write(part, 0, n);
            return out.toByteArray();
        }
    }
}
