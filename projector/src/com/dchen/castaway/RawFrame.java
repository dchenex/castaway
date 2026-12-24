package com.dchen.castaway;

import android.graphics.Bitmap;
import android.graphics.Canvas;
import android.graphics.Color;
import android.graphics.Paint;
import android.graphics.Rect;
import java.util.concurrent.atomic.AtomicInteger;

/**
 * Turns a photo into one 4K H.264 frame that is not compressed at all, so that a video chip shows it as it is. H.264
 * calls these I_PCM blocks: for each 16 x 16 pixels, two fixed bytes and then the plain values. Video colors never
 * go below 16, so the values can't be mistaken for the markers between frames and need no escaping.
 * What is lost is only what every video loses: color is kept for groups of four pixels.
 */
final class RawFrame {
    static final int WIDTH = 3840, HEIGHT = 2160;
    // High profile, level 5.1, BT.709 in the limited range, one reference frame and nothing to wait for or reorder.
    static final byte[] SPS = hex("000000016764" + "0033acb401e0021f602d40404041e1108d40"), PPS = hex("0000000168ce3c80");
    private static final byte[] HEAD = hex("00000001658884a0d0");
    private static final int COLUMNS = WIDTH / 16, ROWS = HEIGHT / 16, BLOCK = 2 + 384;
    static final int SIZE = HEAD.length - 2 + COLUMNS * ROWS * BLOCK + 1;

    private final byte[] out = new byte[SIZE];
    private final Paint smooth = new Paint(Paint.FILTER_BITMAP_FLAG);

    /** The frame, in an array that the next call uses again. */
    byte[] of(Bitmap photo) throws InterruptedException {
        AtomicInteger next = new AtomicInteger();
        Thread[] helpers = new Thread[Math.max(1, Math.min(4, Runtime.getRuntime().availableProcessors()))];
        RuntimeException[] failure = new RuntimeException[1];
        for (int i = 0; i < helpers.length; i++) {
            helpers[i] = new Thread(() -> {
                try {
                    Rows rows = new Rows(photo);
                    for (int row; (row = next.getAndIncrement()) < ROWS; ) rows.write(row);
                } catch (RuntimeException e) { failure[0] = e; }
            }, "raw");
            helpers[i].start();
        }
        for (Thread helper : helpers) helper.join();
        if (failure[0] != null) throw failure[0];
        System.arraycopy(HEAD, 0, out, 0, HEAD.length); // ends with the first block's two bytes in another form
        out[SIZE - 1] = (byte) 0x80;
        return out;
    }

    /** One thread's share of the work, a row of blocks at a time. */
    private final class Rows {
        private final Bitmap photo, strip;
        private final Canvas canvas;
        private final Rect place;
        private final int[] px = new int[WIDTH * 16];

        Rows(Bitmap photo) {
            this.photo = photo;
            int w = photo.getWidth(), h = photo.getHeight();
            boolean exact = w == WIDTH && h == HEIGHT;
            strip = exact ? null : Bitmap.createBitmap(WIDTH, 16, Bitmap.Config.ARGB_8888);
            canvas = exact ? null : new Canvas(strip);
            place = fit(w, h, WIDTH, HEIGHT);
        }

        void write(int row) {
            if (strip == null) photo.getPixels(px, 0, WIDTH, 0, row * 16, WIDTH, 16);
            else {
                canvas.drawColor(Color.BLACK);
                canvas.drawBitmap(photo, null, new Rect(place.left, place.top - row * 16, place.right, place.bottom - row * 16), smooth);
                strip.getPixels(px, 0, WIDTH, 0, 0, WIDTH, 16);
            }
            byte[] out = RawFrame.this.out;
            int to = HEAD.length - 2 + row * COLUMNS * BLOCK;
            for (int column = 0; column < COLUMNS; column++) {
                out[to++] = 0x0D; out[to++] = 0;
                int from = column * 16;
                for (int y = 0; y < 16; y++) {
                    for (int i = from + y * WIDTH, end = i + 16; i < end; i++) {
                        int p = px[i];
                        out[to++] = (byte) ((11966 * (p >> 16 & 255) + 40254 * (p >> 8 & 255) + 4064 * (p & 255) + (16 << 16) + 32768) >> 16);
                    }
                }
                for (int y = 0; y < 16; y += 2) {
                    for (int i = from + y * WIDTH, end = i + 16; i < end; i += 2, to++) {
                        int a = px[i], b = px[i + 1], c = px[i + WIDTH], d = px[i + WIDTH + 1];
                        int red = (a >> 16 & 255) + (b >> 16 & 255) + (c >> 16 & 255) + (d >> 16 & 255);
                        int green = (a >> 8 & 255) + (b >> 8 & 255) + (c >> 8 & 255) + (d >> 8 & 255);
                        int blue = (a & 255) + (b & 255) + (c & 255) + (d & 255);
                        out[to] = (byte) ((-6596 * red - 22189 * green + 28785 * blue + (128 << 18) + 131072) >> 18);
                        out[to + 64] = (byte) ((28785 * red - 26145 * green - 2640 * blue + (128 << 18) + 131072) >> 18);
                    }
                }
                to += 64;
            }
        }
    }

    /** A frame that says "the same again". Some chips hold a frame back until the next ones arrive. */
    static byte[] same(int number) {
        long bits = 1; // first block 0
        bits = bits << 5 | 0b00110; // P slice
        bits = bits << 1 | 1; // picture settings 0
        bits = bits << 4 | number & 15;
        bits = bits << 3; // no fewer references, no reordering, no weights kept
        bits = bits << 1 | 1; // quality change 0
        bits = bits << 3 | 0b010; // no smoothing of block edges
        int skipped = COLUMNS * ROWS + 1; // all blocks skipped
        int length = 32 - Integer.numberOfLeadingZeros(skipped);
        bits = bits << 2 * length - 1 | skipped;
        bits = bits << 1 | 1; // the end
        int count = 1 + 5 + 1 + 4 + 3 + 1 + 3 + 2 * length - 1 + 1, bytes = (count + 7) / 8;
        bits <<= bytes * 8 - count;
        byte[] out = new byte[5 + bytes];
        out[3] = 1; out[4] = 0x41;
        for (int i = 0; i < bytes; i++) out[5 + i] = (byte) (bits >> 8 * (bytes - 1 - i));
        return out;
    }

    /** The largest place for a picture that never changes its shape. */
    static Rect fit(int w, int h, int roomWidth, int roomHeight) {
        double scale = Math.min((double) roomWidth / w, (double) roomHeight / h);
        int width = (int) Math.round(w * scale), height = (int) Math.round(h * scale);
        int left = (roomWidth - width) / 2, top = (roomHeight - height) / 2;
        return new Rect(left, top, left + width, top + height);
    }

    private static byte[] hex(String text) {
        byte[] out = new byte[text.length() / 2];
        for (int i = 0; i < out.length; i++) out[i] = (byte) Integer.parseInt(text.substring(2 * i, 2 * i + 2), 16);
        return out;
    }
}
