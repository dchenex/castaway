package com.dchen.castaway;

import android.content.Context;
import android.net.ConnectivityManager;
import android.net.LinkAddress;
import android.net.LinkProperties;
import java.io.InputStream;
import java.net.Inet4Address;
import java.net.InetSocketAddress;
import java.net.Socket;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Collections;
import java.util.List;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.TimeUnit;

/** Finds Macs that are sharing by asking each address on this network for the TV page. */
final class Finder {
    private static final int FIRST_PORT = 8080, PORTS = 4;
    private static final String[] TITLES = {"<title>Castaway</title>", "<title>Screen to TV</title>"}; // the second is the older name

    /** "address:port" of every sharing device on the first port where any answers. Takes a few seconds. */
    static List<String> find(Context context) throws InterruptedException {
        List<String> neighbours = neighbours(context);
        for (int port = FIRST_PORT; port < FIRST_PORT + PORTS; port++) {
            List<String> found = Collections.synchronizedList(new ArrayList<>());
            ExecutorService pool = Executors.newFixedThreadPool(64);
            try {
                for (String host : neighbours) {
                    String address = host + ":" + port;
                    pool.execute(() -> { if (answers(address)) found.add(address); });
                }
                pool.shutdown();
                pool.awaitTermination(20, TimeUnit.SECONDS);
            } finally {
                pool.shutdownNow();
            }
            if (!found.isEmpty()) {
                List<String> sorted = new ArrayList<>(found);
                Collections.sort(sorted);
                return sorted;
            }
        }
        return new ArrayList<>();
    }

    static boolean answers(String address) {
        int colon = address.lastIndexOf(':');
        try (Socket socket = new Socket()) {
            socket.connect(new InetSocketAddress(address.substring(0, colon), Integer.parseInt(address.substring(colon + 1))), 700);
            socket.setSoTimeout(2000);
            socket.getOutputStream().write("GET / HTTP/1.1\r\nHost: tv\r\nConnection: close\r\n\r\n".getBytes(StandardCharsets.US_ASCII));
            InputStream in = socket.getInputStream();
            byte[] head = new byte[2048];
            int have = 0;
            while (have < head.length) {
                int n = in.read(head, have, head.length - have);
                if (n < 0) break;
                have += n;
            }
            String page = new String(head, 0, have, StandardCharsets.UTF_8);
            return page.contains(TITLES[0]) || page.contains(TITLES[1]);
        } catch (Exception e) {
            return false;
        }
    }

    /** The 254 addresses that share the first three numbers of this device's own address. */
    private static List<String> neighbours(Context context) {
        List<String> all = new ArrayList<>();
        ConnectivityManager manager = (ConnectivityManager) context.getSystemService(Context.CONNECTIVITY_SERVICE);
        LinkProperties link = manager.getLinkProperties(manager.getActiveNetwork());
        if (link == null) return all;
        for (LinkAddress own : link.getLinkAddresses()) {
            if (!(own.getAddress() instanceof Inet4Address)) continue;
            String host = own.getAddress().getHostAddress(), prefix = host.substring(0, host.lastIndexOf('.') + 1);
            for (int i = 1; i < 255; i++) if (!host.equals(prefix + i)) all.add(prefix + i);
        }
        return all;
    }
}
