package com.oqvanta.pesanin;

import android.graphics.Color;
import android.os.Build;
import android.os.Bundle;
import android.view.View;
import android.view.Window;

import androidx.core.graphics.Insets;
import androidx.core.view.ViewCompat;
import androidx.core.view.WindowCompat;
import androidx.core.view.WindowInsetsCompat;
import androidx.core.view.WindowInsetsControllerCompat;

import com.getcapacitor.BridgeActivity;

/** Jarak bar jam, bar bawah, dan keyboard diatur di satu tempat ini, jadi tidak pernah terhitung dua kali. */
public class MainActivity extends BridgeActivity {

    @Override
    public void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        Window w = getWindow();
        WindowCompat.setDecorFitsSystemWindows(w, false);
        View isi = findViewById(android.R.id.content);
        isi.setBackgroundColor(Color.WHITE);
        ViewCompat.setOnApplyWindowInsetsListener(isi, (v, i) -> {
            Insets b = i.getInsets(WindowInsetsCompat.Type.systemBars() | WindowInsetsCompat.Type.displayCutout());
            Insets k = i.getInsets(WindowInsetsCompat.Type.ime());
            v.setPadding(b.left, b.top, b.right, Math.max(b.bottom, k.bottom));
            return WindowInsetsCompat.CONSUMED;
        });
        ViewCompat.requestApplyInsets(isi);
        // Ditunda sedikit supaya tidak ditimpa pengaturan bawaan Capacitor
        w.getDecorView().post(() -> warna(w));
    }

    @SuppressWarnings("deprecation")
    private static void warna(Window w) {
        // Ikon bar jam gelap mulai Android 6, ikon bar bawah gelap mulai Android 8
        w.setStatusBarColor(Color.WHITE);
        w.setNavigationBarColor(Build.VERSION.SDK_INT >= Build.VERSION_CODES.O ? Color.WHITE : Color.BLACK);
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) w.setNavigationBarContrastEnforced(false);
        WindowInsetsControllerCompat c = WindowCompat.getInsetsController(w, w.getDecorView());
        c.setAppearanceLightStatusBars(true);
        c.setAppearanceLightNavigationBars(true);
    }
}
