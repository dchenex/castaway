package com.dchen.castaway;

import android.media.AudioAttributes;
import android.media.AudioFormat;
import android.media.AudioTrack;
import android.media.MediaCodec;
import android.media.MediaCodecInfo;
import android.media.MediaCodecList;
import android.media.MediaFormat;
import android.os.Build;
import android.util.Log;
import android.view.Surface;
import java.io.BufferedInputStream;
import java.io.DataInputStream;
import java.io.IOException;
import java.net.HttpURLConnection;
import java.net.URL;
import java.nio.ByteBuffer;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;

/**
 * Plays the Mac's stream (see StreamServer.swift) with the device's video chip, straight onto the
 * screen's video layer. That layer runs at the full output size even when menus are drawn at 1080p.
 */
final class Player extends Thread {
    interface Listener {
        /** Called before the first picture of a new size. The player waits for `ready`, so nothing is ever drawn stretched. */
        void onSize(int width, int height, Runnable ready);
        void onPicture();
        /** A photo has come. It replaces the video until `onVideo`. */
        void onPhoto();
        /** The video has reached what should be seen instead of the photo. */
        void onVideo();
        void onWaiting();
        void onLost();
        void onWrongCode();
        void onTooManyCodes();
    }

    private static final String TAG = "Castaway";
    private static final int CODEC = 1, SETUP = 2, VIDEO = 3, AUDIO = 4, PHOTO = 6, MAX_PACKET = 32_000_000;
    private static final byte[] START = {0, 0, 0, 1};

    private final String address, code;
    private final Surface surface;
    private final Listener listener;
    private final Pictures pictures;
    private final int pixels;
    private volatile boolean stopped;
    private volatile HttpURLConnection connection;

    private int maxHeight;
    private MediaCodec decoder;
    private Thread drain;
    private byte[] parameters;
    private AudioTrack track;
    private int trackRate;
    private long firstVideo;
    private volatile boolean shown, broken;
    private volatile double videoFrom = Double.NaN; // the stream time at which the video takes over from the photo
    private long markedAt;

    // While a photo is showing, it has the video chip for itself. The video since its last complete frame is kept for later.
    private boolean holding;
    private byte[] heldSetup;
    private final List<byte[]> held = new ArrayList<>();
    private long heldBytes;

    Player(String address, String code, Surface surface, Pictures pictures, int pixels, Listener listener) {
        super("player");
        this.address = address; this.code = code; this.surface = surface; this.pictures = pictures; this.pixels = pixels; this.listener = listener;
        maxHeight = decoderFor(3840, 2160) != null ? 2160 : 1080;
    }

    /** Tells the Mac how long a photo took, for its window. */
    void report(int id, long took) {
        new Thread(() -> {
            try {
                HttpURLConnection http = (HttpURLConnection) new URL("http://" + address + "/report?code=" + code + "&id=" + id + "&still=" + took).openConnection();
                http.setConnectTimeout(2000); http.setReadTimeout(2000);
                http.getResponseCode();
                http.disconnect();
            } catch (IOException e) { /* only a nicety */ }
        }).start();
    }

    /** Returns once nothing draws on the surface any more. */
    void finish() {
        stopped = true;
        HttpURLConnection open = connection;
        interrupt();
        if (open != null) new Thread(open::disconnect).start(); // unblocks a read
        try { join(3000); } catch (InterruptedException e) { currentThread().interrupt(); }
    }

    @Override public void run() {
        while (!stopped) {
            long wait = 2000;
            try {
                HttpURLConnection http = (HttpURLConnection) new URL(
                    "http://" + address + "/stream?code=" + code + "&max=" + maxHeight + "&px=" + pixels).openConnection();
                connection = http;
                http.setConnectTimeout(4000);
                http.setReadTimeout(6000); // the Mac sends something every second
                int status = http.getResponseCode();
                if (stopped) break;
                if (status == 403) { listener.onWrongCode(); return; }
                if (status == 429) { listener.onTooManyCodes(); wait = 10_000; }
                else if (status != 200) throw new IOException("HTTP " + status);
                else { listener.onWaiting(); play(new DataInputStream(new BufferedInputStream(http.getInputStream(), 1 << 16))); }
            } catch (IOException | RuntimeException e) {
                if (stopped) break;
                Log.w(TAG, "stream ended: " + e);
                if (broken && maxHeight > 1080) { maxHeight = 1080; wait = 200; Log.w(TAG, "asking for 1080p"); }
                else listener.onLost();
            } finally {
                closeAll();
            }
            try { if (!stopped) sleep(wait); } catch (InterruptedException e) { /* stopping */ }
        }
    }

    private void play(DataInputStream in) throws IOException {
        while (!stopped) {
            int type = in.readUnsignedByte(), size = in.readInt();
            if (size < 0 || size > MAX_PACKET) throw new IOException("bad packet");
            byte[] data = new byte[size];
            in.readFully(data);
            if (broken) throw new IOException("decoder failed");
            if (type == SETUP && holding) { heldSetup = data; held.clear(); heldBytes = 0; } // a complete frame follows
            else if (type == VIDEO && holding) hold(data);
            else if (type == SETUP) setUp(data);
            else if (type == VIDEO) show(data);
            else if (type == AUDIO) sound(data);
            else if (type == PHOTO) photo(data);
            // The Mac sends something every second, so this also gets a turn when the video does not come.
            if (!Double.isNaN(videoFrom) && System.nanoTime() - markedAt > 6_000_000_000L) reveal();
        }
    }

    // Photos: 4-byte number and 8-byte stream time, then the JPEG file. Without a file, the time at which the video takes over.

    private void photo(byte[] data) throws IOException {
        if (data.length < 12) throw new IOException("bad photo");
        if (data.length == 12) {
            if (!holding) return;
            double from = Double.longBitsToDouble((long) i32(data, 4) << 32 | i32(data, 8) & 0xFFFFFFFFL);
            pictures.release();
            holding = false;
            markedAt = System.nanoTime();
            videoFrom = Double.isInfinite(from) ? 0 : from; // infinite when the Mac can't tell
            if (heldSetup != null) setUp(heldSetup);
            for (byte[] frame : held) show(frame);
            heldSetup = null; held.clear(); heldBytes = 0;
        } else {
            videoFrom = Double.NaN;
            if (!holding) { closeDecoder(); firstVideo = 0; shown = false; holding = true; }
            listener.onPhoto();
            pictures.offer(Arrays.copyOfRange(data, 12, data.length), i32(data, 0));
        }
    }

    private void hold(byte[] data) {
        if (heldSetup == null) return; // useless without a complete frame before it
        held.add(data); heldBytes += data.length;
        if (heldBytes > 40_000_000) { heldSetup = null; held.clear(); heldBytes = 0; }
    }

    private void reveal() { videoFrom = Double.NaN; listener.onVideo(); }

    // Video

    private void setUp(byte[] header) throws IOException {
        int at = find(header, "avcC");
        if (at < 0) throw new IOException("no H.264 setup");
        byte[] config = Arrays.copyOfRange(header, at + 4, header.length);
        int spsSize = u16(config, 6), ppsSize = u16(config, 9 + spsSize);
        byte[] sps = withStart(config, 8, spsSize), pps = withStart(config, 11 + spsSize, ppsSize);
        int entry = find(header, "avc1", at - 100); // the sample entry holds the size before avcC
        int width = u16(header, entry + 28), height = u16(header, entry + 30);
        byte[] now = Arrays.copyOf(sps, sps.length + pps.length);
        System.arraycopy(pps, 0, now, sps.length, pps.length);
        if (decoder != null && Arrays.equals(now, parameters)) return; // sent again with every key frame
        closeDecoder();

        MediaFormat format = MediaFormat.createVideoFormat(MediaFormat.MIMETYPE_VIDEO_AVC, width, height);
        format.setByteBuffer("csd-0", ByteBuffer.wrap(sps));
        format.setByteBuffer("csd-1", ByteBuffer.wrap(pps));
        format.setInteger(MediaFormat.KEY_MAX_INPUT_SIZE, Math.max(2_000_000, width * height * 3 / 2));
        String name = decoderFor(width, height);
        MediaCodec codec = name != null ? MediaCodec.createByCodecName(name) : MediaCodec.createDecoderByType(MediaFormat.MIMETYPE_VIDEO_AVC);
        try {
            codec.configure(format, surface, null, 0);
            codec.start();
        } catch (RuntimeException e) {
            codec.release();
            broken = true;
            throw e;
        }
        Log.i(TAG, "decoder " + codec.getName() + " for " + width + "x" + height);
        decoder = codec; parameters = now; shown = false; firstVideo = 0;
        drain = new Thread(() -> drain(codec), "pictures");
        drain.start();
    }

    /** Each video packet is one frame: a moof box, then an mdat box with length-prefixed units. */
    private void show(byte[] data) throws IOException {
        if (decoder == null) return;
        long now = System.nanoTime() / 1000;
        if (firstVideo == 0) firstVideo = now;
        else if (!shown && now - firstVideo > 10_000_000) { broken = true; throw new IOException("no picture after 10 seconds"); }
        int at = i32(data, 0) + 8;
        int slot = -1;
        while (slot < 0) {
            if (stopped || broken) return;
            slot = decoder.dequeueInputBuffer(50_000);
            if (System.nanoTime() / 1000 - now > 5_000_000) { broken = true; throw new IOException("decoder stuck"); }
        }
        ByteBuffer buffer = decoder.getInputBuffer(slot);
        buffer.clear();
        if (at < 8 || data.length - at > buffer.capacity()) {
            broken = true;
            throw new IOException("frame of " + data.length + " bytes does not fit");
        }
        boolean key = false;
        while (at + 4 < data.length) {
            int size = i32(data, at);
            if (size <= 0 || size > data.length - at - 4) throw new IOException("bad frame");
            key |= (data[at + 4] & 31) == 5;
            buffer.put(START).put(data, at + 4, size); // the length prefix becomes a start code
            at += 4 + size;
        }
        decoder.queueInputBuffer(slot, 0, buffer.position(), endOf(data), key ? MediaCodec.BUFFER_FLAG_KEY_FRAME : 0);
    }

    /** The stream time of a frame in microseconds, from its moof box. */
    private static long endOf(byte[] data) {
        int start = find(data, "tfdt"), run = find(data, "trun");
        if (start < 0 || run < 0) return 0;
        long ticks = ((long) i32(data, start + 8) << 32 | i32(data, start + 12) & 0xFFFFFFFFL) + i32(data, run + 16);
        return ticks * 100 / 9; // 90,000 a second
    }

    private void drain(MediaCodec codec) {
        MediaCodec.BufferInfo info = new MediaCodec.BufferInfo();
        int width = 0, height = 0;
        try {
            while (!currentThread().isInterrupted()) {
                int slot = codec.dequeueOutputBuffer(info, 100_000);
                if (slot == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                    MediaFormat f = codec.getOutputFormat();
                    boolean crop = f.containsKey("crop-right") && f.containsKey("crop-bottom");
                    width = crop ? f.getInteger("crop-right") - f.getInteger("crop-left") + 1 : f.getInteger(MediaFormat.KEY_WIDTH);
                    height = crop ? f.getInteger("crop-bottom") - f.getInteger("crop-top") + 1 : f.getInteger(MediaFormat.KEY_HEIGHT);
                    CountDownLatch ready = new CountDownLatch(1);
                    listener.onSize(width, height, ready::countDown);
                    if (!ready.await(2, TimeUnit.SECONDS)) Log.w(TAG, "the screen did not get ready");
                } else if (slot >= 0) {
                    boolean old = info.presentationTimeUs / 1e6 < videoFrom - 0.001; // false while videoFrom is NaN
                    codec.releaseOutputBuffer(slot, !old); // a buffer drawn on the screen may report size 0
                    if (old) continue;
                    if (!Double.isNaN(videoFrom)) reveal();
                    if (!shown) {
                        shown = true;
                        Log.i(TAG, "showing " + width + "x" + height);
                        listener.onPicture();
                    }
                }
            }
        } catch (InterruptedException e) {
            // closing
        } catch (IllegalStateException e) {
            if (!currentThread().isInterrupted()) { Log.w(TAG, "decoder failed: " + e); broken = true; }
        }
    }

    /** A decoder that can play this size, preferring the video chip over slow software. Null if there is none. */
    static String decoderFor(int width, int height) {
        String software = null;
        boolean hasChip = false;
        for (MediaCodecInfo info : new MediaCodecList(MediaCodecList.REGULAR_CODECS).getCodecInfos()) {
            if (info.isEncoder() || !Arrays.asList(info.getSupportedTypes()).contains(MediaFormat.MIMETYPE_VIDEO_AVC)) continue;
            String name = info.getName().toLowerCase();
            if (name.contains("secure") || name.contains("low_latency")) continue;
            boolean chip = Build.VERSION.SDK_INT >= 29 ? info.isHardwareAccelerated()
                : !name.startsWith("omx.google.") && !name.startsWith("c2.android.");
            hasChip |= chip;
            if (!info.getCapabilitiesForType(MediaFormat.MIMETYPE_VIDEO_AVC).getVideoCapabilities().isSizeSupported(width, height)) continue;
            if (chip) return info.getName();
            if (software == null) software = info.getName();
        }
        return hasChip ? null : software;
    }

    // Sound: 8-byte time, 4-byte rate, then 16-bit stereo samples.

    private void sound(byte[] data) {
        if (!shown || data.length <= 12) return;
        int rate = i32(data, 8);
        if (track == null || rate != trackRate) {
            closeSound();
            int smallest = AudioTrack.getMinBufferSize(rate, AudioFormat.CHANNEL_OUT_STEREO, AudioFormat.ENCODING_PCM_16BIT);
            track = new AudioTrack(
                new AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA).setContentType(AudioAttributes.CONTENT_TYPE_MOVIE).build(),
                new AudioFormat.Builder().setSampleRate(rate).setChannelMask(AudioFormat.CHANNEL_OUT_STEREO).setEncoding(AudioFormat.ENCODING_PCM_16BIT).build(),
                Math.max(smallest, rate), AudioTrack.MODE_STREAM, 0); // a quarter of a second
            trackRate = rate;
            track.play();
        }
        track.write(data, 12, data.length - 12, AudioTrack.WRITE_NON_BLOCKING); // what does not fit is dropped, to stay live
    }

    private void closeSound() {
        if (track != null) { track.release(); track = null; }
    }

    private void closeDecoder() {
        if (decoder == null) return;
        drain.interrupt();
        try { drain.join(1000); } catch (InterruptedException e) { /* stopping */ }
        try { decoder.stop(); } catch (IllegalStateException e) { /* already failed */ }
        decoder.release();
        decoder = null; parameters = null;
    }

    private void closeAll() {
        interrupted(); // so that waiting for the decoder still works while stopping
        closeDecoder(); closeSound();
        pictures.release();
        holding = false; heldSetup = null; held.clear(); heldBytes = 0;
        if (connection != null) connection.disconnect();
        broken = false; shown = false; firstVideo = 0; videoFrom = Double.NaN;
    }

    private static int u16(byte[] b, int at) { return (b[at] & 255) << 8 | b[at + 1] & 255; }
    private static int i32(byte[] b, int at) { return u16(b, at) << 16 | u16(b, at + 2); }
    private static int find(byte[] b, String name) { return find(b, name, 0); }
    private static int find(byte[] b, String name, int from) {
        for (int i = Math.max(0, from); i + 4 <= b.length; i++) {
            if (b[i] == name.charAt(0) && b[i + 1] == name.charAt(1) && b[i + 2] == name.charAt(2) && b[i + 3] == name.charAt(3)) return i;
        }
        return -1;
    }
    private static byte[] withStart(byte[] b, int at, int size) {
        byte[] out = new byte[size + 4];
        out[3] = 1;
        System.arraycopy(b, at, out, 4, size);
        return out;
    }
}
