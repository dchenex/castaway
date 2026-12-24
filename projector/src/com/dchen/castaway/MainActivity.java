package com.dchen.castaway;

import android.app.Activity;
import android.content.Intent;
import android.content.SharedPreferences;
import android.graphics.Color;
import android.net.Uri;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.util.Log;
import android.view.Display;
import android.view.Gravity;
import android.view.KeyEvent;
import android.view.SurfaceHolder;
import android.view.SurfaceView;
import android.view.View;
import android.view.ViewGroup;
import android.view.WindowManager;
import android.widget.Button;
import android.widget.FrameLayout;
import android.widget.LinearLayout;
import android.widget.TextView;
import java.util.List;

/** One screen: finds the Mac, asks for its code the first time, then shows its picture. */
public final class MainActivity extends Activity implements SurfaceHolder.Callback, Player.Listener, Pictures.Listener {
    private final Handler main = new Handler(Looper.getMainLooper());
    private SharedPreferences saved;
    private FrameLayout root;
    private SurfaceView screen, layer;
    private Pictures pictures;
    private View cover;
    private LinearLayout panel, choices;
    private TextView message, detail, digits, note;

    private Player player;
    private Thread search;
    private boolean hasSurface, described, hasPhoto, drawn, wantsDrawn; // drawn: by the app, not by the video chip
    private String address, code, typed = "";
    private int pictureWidth, pictureHeight, photoWidth, photoHeight;

    @Override protected void onCreate(Bundle state) {
        super.onCreate(state);
        saved = getSharedPreferences("mac", MODE_PRIVATE);
        address = saved.getString("address", null);
        code = saved.getString("code", null);
        wantsDrawn = saved.getBoolean("drawn", false);
        getWindow().addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
        useSharpestMode(this);
        build();
        openLink(getIntent());
    }

    @Override protected void onNewIntent(Intent intent) {
        super.onNewIntent(intent);
        if (openLink(intent) && hasSurface) begin();
    }

    /** castaway://192.168.1.20:8080/4821 */
    private boolean openLink(Intent intent) {
        Uri link = intent.getData();
        if (link == null || link.getHost() == null || link.getPath() == null) return false;
        String host = link.getHost(), number = link.getPath().replace("/", "");
        boolean home = host.matches("(10|192\\.168|172\\.(1[6-9]|2\\d|3[01]))(\\.\\d{1,3}){2,3}"); // only this network
        if (!home || !number.matches("\\d{4}")) return false;
        address = host + ":" + (link.getPort() > 0 ? link.getPort() : 8080);
        code = number;
        saved.edit().putString("address", address).putString("code", code).apply();
        return true;
    }

    /** Asks for the largest output the projector accepts, such as 3840 x 2160. */
    static void useSharpestMode(Activity activity) {
        Display display = activity.getWindowManager().getDefaultDisplay();
        Display.Mode now = display.getMode(), best = now;
        for (Display.Mode mode : display.getSupportedModes()) {
            long size = (long) mode.getPhysicalWidth() * mode.getPhysicalHeight(), top = (long) best.getPhysicalWidth() * best.getPhysicalHeight();
            boolean closer = Math.abs(mode.getRefreshRate() - now.getRefreshRate()) < Math.abs(best.getRefreshRate() - now.getRefreshRate());
            if (size > top || size == top && closer) best = mode;
        }
        if (best.getModeId() == now.getModeId()) return;
        WindowManager.LayoutParams window = activity.getWindow().getAttributes();
        window.preferredDisplayModeId = best.getModeId();
        activity.getWindow().setAttributes(window);
    }

    /** The largest 16:9 that fits, which is the shape of everything the Mac sends. */
    static FrameLayout.LayoutParams wide(Activity activity) {
        int w = activity.getResources().getDisplayMetrics().widthPixels, h = activity.getResources().getDisplayMetrics().heightPixels;
        if (w * 9 > h * 16) w = h * 16 / 9; else h = w * 9 / 16;
        return new FrameLayout.LayoutParams(w, h, Gravity.CENTER);
    }

    // Finding and connecting

    @Override public void surfaceCreated(SurfaceHolder holder) { hasSurface = true; begin(); }
    @Override public void surfaceChanged(SurfaceHolder holder, int format, int width, int height) {}
    @Override public void surfaceDestroyed(SurfaceHolder holder) { hasSurface = false; halt(); }

    private void halt() {
        if (search != null) { search.interrupt(); search = null; }
        if (pictures != null) pictures.finish(); // first, because the player waits for it
        if (player != null) { player.finish(); player = null; pictures = null; }
        dropPhoto();
    }

    private void begin() {
        halt();
        if (!hasSurface) return;
        if (address == null) { look(); return; }
        if (code == null) { askForCode(""); return; }
        say("Connecting to your Mac…", address);
        pictures = new Pictures(layer, screen.getHolder().getSurface(), wantsDrawn, this);
        pictures.start();
        player = new Player(address, code, screen.getHolder().getSurface(), pictures, getWindowManager().getDefaultDisplay().getMode().getPhysicalWidth(), this);
        player.start();
    }

    private void look() {
        halt();
        say("Looking for your Mac…", "Open Castaway on your Mac. Both need to be on the same Wi-Fi.");
        LinearLayout row = row();
        row.addView(button("4K check", this::check));
        choices.addView(row);
        row.getChildAt(0).requestFocus();
        Thread me = new Thread("search") {
            @Override public void run() { try {
                List<String> found = Finder.find(MainActivity.this);
                while (found.isEmpty()) { sleep(2000); found = Finder.find(MainActivity.this); }
                List<String> all = found;
                main.post(() -> { if (search == this) offer(all); });
            } catch (InterruptedException e) { /* no longer looking */ } }
        };
        search = me;
        me.start();
    }

    private void offer(List<String> found) {
        Log.i("Castaway", "found " + found);
        search = null;
        if (found.contains(address)) { begin(); return; } // the same Mac as before is back
        if (found.size() == 1) { use(found.get(0)); return; }
        say("Which one should be shown?", "Each sharing device shows its address in the app.");
        LinearLayout row = row();
        for (String one : found) row.addView(button(one, () -> use(one)));
        choices.addView(row);
        row.getChildAt(0).requestFocus();
    }

    private void use(String found) {
        address = found;
        saved.edit().putString("address", address).apply();
        begin();
    }

    // What the player reports, from its own threads

    private void fromPlayer(Runnable action) {
        Thread sender = player;
        main.post(() -> { if (player != null && player == sender) action.run(); });
    }

    /** Covers the old picture while the video layer takes the new one's shape. */
    @Override public void onSize(int width, int height, Runnable ready) {
        fromPlayer(() -> {
            pictureWidth = width; pictureHeight = height;
            if (!fit()) { ready.run(); return; }
            if (!hasPhoto || !drawn) cover.setVisibility(View.VISIBLE);
            main.postDelayed(ready, 100); // a few frames, for the new shape to reach the screen
        });
    }

    @Override public void onPicture() {
        fromPlayer(() -> {
            if (hasPhoto) return;
            panel.setVisibility(View.GONE);
            main.postDelayed(() -> cover.setVisibility(View.GONE), 100);
            describeOnce();
        });
    }

    @Override public void onPhoto() { fromPlayer(() -> hasPhoto = true); }
    @Override public void onNeedsLayer() { fromPlayer(() -> layer.setVisibility(View.VISIBLE)); }

    @Override public void onShown(int id, int width, int height, boolean wasDrawn, long took) {
        fromPlayer(() -> {
            if (!hasPhoto) return;
            photoWidth = width; photoHeight = height; drawn = wasDrawn;
            layer.setVisibility(drawn ? View.VISIBLE : View.GONE);
            if (took < 10_000) player.report(id, took); // not when it is shown again later
            panel.setVisibility(View.GONE);
            main.postDelayed(() -> cover.setVisibility(View.GONE), 100);
            describeOnce();
        });
    }

    @Override public void onVideo() { fromPlayer(this::dropPhoto); }

    private void dropPhoto() { hasPhoto = false; drawn = false; layer.setVisibility(View.GONE); }

    /** Not at every switch between photos and videos. */
    private void describeOnce() { if (!described) describe(); described = true; }

    @Override public void onWaiting() {
        fromPlayer(() -> say("Connected to your Mac", "Open a photo in Google Photos on your Mac, or share your screen."));
    }

    /** The Mac may have a new address, so look for it again if it no longer answers. */
    @Override public void onLost() {
        fromPlayer(() -> {
            dropPhoto();
            say("Waiting for your Mac…", "Open Castaway on your Mac. Both need to be on the same Wi-Fi.");
            String old = address;
            Player lost = player;
            new Thread(() -> {
                if (!Finder.answers(old)) main.post(() -> { if (player == lost && lost != null) look(); });
            }).start();
        });
    }

    @Override public void onWrongCode() { fromPlayer(() -> askForCode(code == null ? "" : "That code is not right. ")); }
    @Override public void onTooManyCodes() { fromPlayer(() -> say("Too many wrong codes", "Trying again in a few seconds.")); }

    // Screens

    private void build() {
        root = new FrameLayout(this);
        root.setBackgroundColor(Color.BLACK);
        screen = new SurfaceView(this);
        screen.getHolder().addCallback(this);
        root.addView(screen, new FrameLayout.LayoutParams(-1, -1, Gravity.CENTER));
        root.addOnLayoutChangeListener((v, l, t, r, b, ol, ot, or, ob) -> { if (r - l != or - ol || b - t != ob - ot) root.post(this::fit); });

        layer = new SurfaceView(this);
        Pictures.prepare(layer);
        root.addView(layer, wide(this));

        cover = new View(this);
        cover.setBackgroundColor(Color.BLACK);
        cover.setVisibility(View.GONE);
        root.addView(cover, new FrameLayout.LayoutParams(-1, -1));

        panel = new LinearLayout(this);
        panel.setOrientation(LinearLayout.VERTICAL);
        panel.setGravity(Gravity.CENTER);
        panel.setBackgroundColor(0xFF11161D);
        message = text(28); detail = text(16); digits = text(34);
        detail.setTextColor(0xFFB4BEC8);
        choices = new LinearLayout(this);
        choices.setOrientation(LinearLayout.VERTICAL);
        choices.setGravity(Gravity.CENTER);
        panel.addView(message); panel.addView(detail); panel.addView(digits); panel.addView(choices);
        root.addView(panel, new FrameLayout.LayoutParams(-1, -1));

        note = text(14);
        note.setBackgroundColor(0xB0000000);
        note.setVisibility(View.GONE);
        root.addView(note, new FrameLayout.LayoutParams(-2, -2, Gravity.BOTTOM | Gravity.CENTER_HORIZONTAL));
        setContentView(root);
    }

    private void say(String title, String more) {
        message.setText(title); detail.setText(more);
        digits.setVisibility(View.GONE);
        choices.removeAllViews();
        note.setVisibility(View.GONE);
        panel.setVisibility(View.VISIBLE);
    }

    private void askForCode(String problem) {
        halt();
        say("Type the four-digit code", problem + "It is at the end of the address in the Mac app, after the last slash.");
        code = null; typed = "";
        digits.setVisibility(View.VISIBLE);
        showTyped();
        LinearLayout numbers = row(), others = row();
        for (int i = 1; i <= 10; i++) { int n = i % 10; numbers.addView(button("" + n, () -> type(n)), new LinearLayout.LayoutParams(dp(64), -2)); } // a TV is 960 wide
        others.addView(button("Delete", this::erase));
        others.addView(button("Look for another Mac", () -> { address = null; look(); }));
        choices.addView(numbers); choices.addView(others);
        numbers.getChildAt(0).requestFocus();
    }

    private void type(int digit) {
        if (typed.length() == 4) return;
        typed += digit;
        showTyped();
        if (typed.length() < 4) return;
        code = typed;
        saved.edit().putString("code", code).apply();
        begin();
    }

    private void erase() {
        if (!typed.isEmpty()) typed = typed.substring(0, typed.length() - 1);
        showTyped();
    }

    private void showTyped() {
        StringBuilder out = new StringBuilder();
        for (int i = 0; i < 4; i++) out.append(i < typed.length() ? typed.charAt(i) : '–').append(i < 3 ? "  " : "");
        digits.setText(out);
    }

    /** Number keys work too. While something is on screen, OK shows its size, and OK again opens the 4K check. Up or down compares. */
    @Override public boolean onKeyDown(int key, KeyEvent event) {
        boolean asking = panel.getVisibility() == View.VISIBLE && digits.getVisibility() == View.VISIBLE;
        if (asking && key >= KeyEvent.KEYCODE_0 && key <= KeyEvent.KEYCODE_9) { type(key - KeyEvent.KEYCODE_0); return true; }
        if (asking && key == KeyEvent.KEYCODE_DEL) { erase(); return true; }
        if (panel.getVisibility() == View.GONE && (key == KeyEvent.KEYCODE_DPAD_CENTER || key == KeyEvent.KEYCODE_ENTER)) {
            if (note.getVisibility() != View.VISIBLE) describe();
            else if (event.getRepeatCount() == 0) check();
            return true;
        }
        if (panel.getVisibility() == View.GONE && hasPhoto && (key == KeyEvent.KEYCODE_DPAD_UP || key == KeyEvent.KEYCODE_DPAD_DOWN)) {
            if (event.getRepeatCount() > 0) return true;
            wantsDrawn = !wantsDrawn;
            saved.edit().putBoolean("drawn", wantsDrawn).apply();
            described = false; // says which way it is once it shows
            pictures.setDrawn(wantsDrawn);
            return true;
        }
        return super.onKeyDown(key, event);
    }

    private void check() { startActivity(new Intent(this, CheckActivity.class)); }

    private final Runnable hideNote = () -> note.setVisibility(View.GONE);

    private void describe() {
        Display.Mode mode = getWindowManager().getDefaultDisplay().getMode();
        String what = !hasPhoto ? "Video, " + pictureWidth + " × " + pictureHeight
            : (drawn ? "Way B: photo drawn by the app" : "Way A: photo as one uncompressed 4K frame") + ", from " + photoWidth + " × " + photoHeight;
        String text = what + ", projector output " + mode.getPhysicalWidth() + " × " + mode.getPhysicalHeight();
        Log.i("Castaway", text);
        note.setText(text + (!hasPhoto ? "" : drawn && !wantsDrawn ? "\nWay A, one uncompressed 4K frame, does not work here" : "\nUp or down: compare way A with way B") + "\nPress OK now for the 4K check");
        note.setVisibility(View.VISIBLE);
        main.removeCallbacks(hideNote);
        main.postDelayed(hideNote, 8000);
    }

    /** As large as fits without ever changing the picture's shape. Returns whether the size changed. */
    private boolean fit() {
        int w = root.getWidth(), h = root.getHeight();
        if (pictureWidth == 0 || w == 0) return false;
        double scale = Math.min((double) w / pictureWidth, (double) h / pictureHeight);
        int width = (int) Math.round(pictureWidth * scale), height = (int) Math.round(pictureHeight * scale);
        if (screen.getWidth() == width && screen.getHeight() == height) return false;
        ViewGroup.LayoutParams size = screen.getLayoutParams();
        size.width = width; size.height = height;
        screen.setLayoutParams(size);
        return true;
    }

    private TextView text(int size) {
        TextView view = new TextView(this);
        view.setTextSize(size);
        view.setTextColor(0xFFEEF2F6);
        view.setGravity(Gravity.CENTER);
        view.setPadding(dp(32), dp(8), dp(32), dp(8));
        return view;
    }

    private LinearLayout row() {
        LinearLayout row = new LinearLayout(this);
        row.setGravity(Gravity.CENTER);
        row.setPadding(0, dp(8), 0, 0);
        return row;
    }

    private Button button(String label, Runnable action) {
        Button button = new Button(this);
        button.setText(label);
        button.setAllCaps(false);
        button.setTextSize(16);
        button.setMinWidth(dp(56)); button.setMinimumWidth(dp(56));
        button.setOnClickListener(v -> action.run());
        button.setFocusableInTouchMode(true); // so the first button is ready for the remote
        button.setOnFocusChangeListener((v, on) -> {
            button.setTextColor(on ? 0xFF1B1400 : 0xFFEEF2F6);
            button.getBackground().setTint(on ? 0xFFFFC857 : 0xFF2A323C);
        });
        button.setTextColor(0xFFEEF2F6);
        button.getBackground().mutate().setTint(0xFF2A323C);
        return button;
    }

    private int dp(int value) { return Math.round(value * getResources().getDisplayMetrics().density); }
}
