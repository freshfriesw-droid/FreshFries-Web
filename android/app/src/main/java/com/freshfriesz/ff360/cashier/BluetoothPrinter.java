package com.freshfriesz.ff360.cashier;

import android.annotation.SuppressLint;
import android.bluetooth.BluetoothAdapter;
import android.bluetooth.BluetoothDevice;
import android.bluetooth.BluetoothSocket;
import android.os.Build;
import java.io.IOException;
import java.io.OutputStream;
import java.util.ArrayList;
import java.util.List;
import java.util.Set;
import java.util.UUID;

/**
 * Sends a validated raster job to an already paired printer over classic Bluetooth (SPP).
 * Pairing happens in Android's own Bluetooth settings; this class never scans or pairs.
 * Callers hold BLUETOOTH_CONNECT (Android 12+) before calling. The app never holds BLUETOOTH_SCAN,
 * so on Android 12+ nothing here may touch discovery (cancelDiscovery needs SCAN there).
 */
@SuppressLint("MissingPermission")
final class BluetoothPrinter {
    static final UUID SPP = UUID.fromString("00001101-0000-1000-8000-00805F9B34FB");
    // Field-test values for the Rongta RPP300; adjust only with a recorded printer test.
    static final int CHUNK = 512;
    static final int CHUNK_PAUSE_MS = 8;

    static final class Printer {
        final String name;
        final String address;

        Printer(String name, String address) {
            this.name = name;
            this.address = address;
        }
    }

    static final class PrintError extends Exception {
        final String code;

        PrintError(String code) {
            super(code);
            this.code = code;
        }
    }

    private BluetoothPrinter() {}

    /**
     * Whether print() may cancel a running discovery before connecting. Below Android 12 that needs
     * BLUETOOTH_ADMIN, which the manifest grants up to API 30; from Android 12 it needs BLUETOOTH_SCAN,
     * which this app does not request, so it is skipped (the app never starts a discovery itself).
     */
    static boolean cancelsDiscovery(int sdk) {
        return sdk < Build.VERSION_CODES.S;
    }

    static List<Printer> paired(BluetoothAdapter adapter) throws PrintError {
        if (adapter == null) throw new PrintError("bluetooth_unavailable");
        if (!adapter.isEnabled()) throw new PrintError("bluetooth_off");
        List<Printer> out = new ArrayList<>();
        Set<BluetoothDevice> bonded = adapter.getBondedDevices();
        if (bonded != null) {
            for (BluetoothDevice d : bonded) {
                String name = d.getName();
                out.add(new Printer(name == null ? "" : name, d.getAddress()));
            }
        }
        return out;
    }

    /** Blocking; run on a background thread. Returns the number of bytes written. */
    static int print(BluetoothAdapter adapter, String address, byte[] job) throws PrintError {
        if (adapter == null) throw new PrintError("bluetooth_unavailable");
        if (!adapter.isEnabled()) throw new PrintError("bluetooth_off");
        BluetoothDevice target = null;
        for (BluetoothDevice d : adapter.getBondedDevices()) {
            if (address.equals(d.getAddress())) target = d;
        }
        if (target == null) throw new PrintError("not_paired");
        if (cancelsDiscovery(Build.VERSION.SDK_INT)) adapter.cancelDiscovery();
        BluetoothSocket socket = null;
        try {
            socket = target.createRfcommSocketToServiceRecord(SPP);
            try {
                socket.connect();
            } catch (IOException e) {
                throw new PrintError("connect_failed");
            }
            try {
                OutputStream out = socket.getOutputStream();
                for (int o = 0; o < job.length; o += CHUNK) {
                    out.write(job, o, Math.min(CHUNK, job.length - o));
                    out.flush();
                    Thread.sleep(CHUNK_PAUSE_MS);
                }
                // Give the printer time to drain its buffer before the link closes.
                Thread.sleep(Math.min(3000, 300 + job.length / 50));
            } catch (IOException e) {
                throw new PrintError("write_failed");
            } catch (InterruptedException e) {
                Thread.currentThread().interrupt();
                throw new PrintError("write_failed");
            }
            return job.length;
        } catch (IOException e) {
            throw new PrintError("connect_failed");
        } finally {
            if (socket != null) {
                try {
                    socket.close();
                } catch (IOException ignored) {
                    // Nothing more to do; the next print opens a new link.
                }
            }
        }
    }
}
