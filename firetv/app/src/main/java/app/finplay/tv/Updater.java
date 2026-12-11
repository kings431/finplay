package app.finplay.tv;

import android.app.Activity;
import android.app.AlertDialog;
import android.app.PendingIntent;
import android.app.ProgressDialog;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.content.pm.PackageInstaller;
import android.net.Uri;
import android.os.Build;
import android.os.Handler;
import android.os.Looper;
import android.provider.Settings;
import android.widget.Toast;

import org.json.JSONArray;
import org.json.JSONObject;

import java.io.ByteArrayOutputStream;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.HttpURLConnection;
import java.net.URL;

/**
 * Keeps Fire TV on the same version as everything else: each release on GitHub carries
 * Finplay-FireTV.apk (built from the same TV bundle as the Samsung package), and this
 * offers it when it's newer than what's installed, then hands it to Android's installer.
 */
final class Updater {
    private static final String ACTION_INSTALLED = "app.finplay.tv.INSTALL_STATUS";
    private static final String ASSET_SUFFIX = "FireTV.apk";

    private final Activity activity;
    private final Handler main = new Handler(Looper.getMainLooper());
    private boolean busy;
    private BroadcastReceiver receiver;

    Updater(Activity activity) {
        this.activity = activity;
    }

    /** Looks for a newer release; `asked` says the user pressed "Check now", so "up to date" is worth saying. */
    void check(final boolean asked) {
        if (busy) return;
        busy = true;
        new Thread(() -> {
            try {
                JSONObject release = new JSONObject(new String(get(BuildConfig.RELEASES_URL), "UTF-8"));
                String version = release.optString("tag_name", "").replaceFirst("^v", "");
                String apk = null;
                JSONArray assets = release.optJSONArray("assets");
                for (int i = 0; assets != null && i < assets.length(); i++) {
                    JSONObject asset = assets.getJSONObject(i);
                    if (asset.optString("name").endsWith(ASSET_SUFFIX)) apk = asset.optString("browser_download_url");
                }
                final String found = apk;
                if (found != null && newer(version, BuildConfig.VERSION_NAME)) main.post(() -> offer(version, found));
                else main.post(() -> {
                    busy = false;
                    if (asked) toast("Finplay " + BuildConfig.VERSION_NAME + " is the latest version.");
                });
            } catch (Exception error) {
                main.post(() -> {
                    busy = false;
                    if (asked) toast("Couldn't check for updates. Is the Fire TV online?");
                });
            }
        }).start();
    }

    private void offer(String version, String url) {
        if (activity.isFinishing()) return;
        new AlertDialog.Builder(activity)
                .setTitle("Finplay " + version + " is ready")
                .setMessage("You have " + BuildConfig.VERSION_NAME + ". Update now? It takes a minute, and Finplay reopens on the new version.")
                .setPositiveButton("Update", (dialog, which) -> download(version, url))
                .setNegativeButton("Later", (dialog, which) -> busy = false)
                .setOnCancelListener(dialog -> busy = false)
                .show();
    }

    @SuppressWarnings("deprecation")
    private void download(String version, String url) {
        // Android only lets an app install packages once it's been allowed to.
        if (Build.VERSION.SDK_INT >= 26 && !activity.getPackageManager().canRequestPackageInstalls()) {
            busy = false;
            new AlertDialog.Builder(activity)
                    .setTitle("Allow Finplay to update itself")
                    .setMessage("On the next screen, turn on Finplay, then come back and choose Settings, Updates, Check now.")
                    .setPositiveButton("Open settings", (dialog, which) -> {
                        try {
                            activity.startActivity(new Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:" + activity.getPackageName())));
                        } catch (Exception missing) {
                            activity.startActivity(new Intent(Settings.ACTION_SECURITY_SETTINGS));
                        }
                    })
                    .setNegativeButton("Later", null)
                    .show();
            return;
        }
        final ProgressDialog progress = new ProgressDialog(activity);
        progress.setTitle("Downloading Finplay " + version);
        progress.setProgressStyle(ProgressDialog.STYLE_HORIZONTAL);
        progress.setMax(100);
        progress.setCancelable(false);
        progress.show();
        new Thread(() -> {
            try {
                install(url, percent -> main.post(() -> progress.setProgress(percent)));
                main.post(progress::dismiss);
            } catch (Exception error) {
                main.post(() -> {
                    progress.dismiss();
                    busy = false;
                    toast("The update didn't download. Try again from Settings.");
                });
            }
        }).start();
    }

    private interface Progress {
        void report(int percent);
    }

    /** Streams the APK straight into an install session; Android then asks to confirm. */
    private void install(String url, Progress progress) throws Exception {
        PackageInstaller installer = activity.getPackageManager().getPackageInstaller();
        PackageInstaller.SessionParams params = new PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL);
        int id = installer.createSession(params);
        PackageInstaller.Session session = installer.openSession(id);
        HttpURLConnection connection = open(url);
        try (InputStream in = connection.getInputStream(); OutputStream out = session.openWrite("finplay.apk", 0, connection.getContentLength())) {
            long total = connection.getContentLength();
            long done = 0;
            byte[] buffer = new byte[64 * 1024];
            int read;
            int last = -1;
            while ((read = in.read(buffer)) != -1) {
                out.write(buffer, 0, read);
                done += read;
                int percent = total > 0 ? (int) (done * 100 / total) : 0;
                if (percent != last) progress.report(last = percent);
            }
            session.fsync(out);
        } finally {
            connection.disconnect();
        }
        listen();
        Intent intent = new Intent(ACTION_INSTALLED).setPackage(activity.getPackageName());
        int flags = PendingIntent.FLAG_UPDATE_CURRENT;
        // The installer fills in the result, so from Android 12 the intent must be mutable.
        if (Build.VERSION.SDK_INT >= 31) flags |= PendingIntent.FLAG_MUTABLE;
        session.commit(PendingIntent.getBroadcast(activity, id, intent, flags).getIntentSender());
        session.close();
    }

    /** The installer reports back here: first to ask the user to confirm, then with the result. */
    private void listen() {
        if (receiver != null) return;
        receiver = new BroadcastReceiver() {
            @Override
            public void onReceive(Context context, Intent intent) {
                int status = intent.getIntExtra(PackageInstaller.EXTRA_STATUS, PackageInstaller.STATUS_FAILURE);
                if (status == PackageInstaller.STATUS_PENDING_USER_ACTION) {
                    Intent confirm = intent.getParcelableExtra(Intent.EXTRA_INTENT);
                    if (confirm != null) activity.startActivity(confirm.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK));
                    return;
                }
                busy = false;
                if (status != PackageInstaller.STATUS_SUCCESS) toast("The update wasn't installed.");
            }
        };
        IntentFilter filter = new IntentFilter(ACTION_INSTALLED);
        if (Build.VERSION.SDK_INT >= 33) activity.registerReceiver(receiver, filter, Context.RECEIVER_NOT_EXPORTED);
        else activity.registerReceiver(receiver, filter);
    }

    void close() {
        if (receiver == null) return;
        try {
            activity.unregisterReceiver(receiver);
        } catch (IllegalArgumentException ignored) {
            // Already gone.
        }
        receiver = null;
    }

    private void toast(String text) {
        Toast.makeText(activity, text, Toast.LENGTH_LONG).show();
    }

    private static HttpURLConnection open(String address) throws Exception {
        // GitHub sends downloads on to another host; follow by hand so it works on every Android version.
        for (int hops = 0; hops < 5; hops++) {
            HttpURLConnection connection = (HttpURLConnection) new URL(address).openConnection();
            connection.setConnectTimeout(15000);
            connection.setReadTimeout(30000);
            connection.setInstanceFollowRedirects(false);
            connection.setRequestProperty("User-Agent", "Finplay-FireTV/" + BuildConfig.VERSION_NAME);
            connection.setRequestProperty("Accept", "application/vnd.github+json, application/octet-stream");
            int code = connection.getResponseCode();
            if (code >= 300 && code < 400) {
                address = new URL(new URL(address), connection.getHeaderField("Location")).toString();
                connection.disconnect();
                continue;
            }
            if (code != 200) throw new Exception("HTTP " + code);
            return connection;
        }
        throw new Exception("Too many redirects");
    }

    private static byte[] get(String address) throws Exception {
        HttpURLConnection connection = open(address);
        try (InputStream in = connection.getInputStream()) {
            ByteArrayOutputStream out = new ByteArrayOutputStream();
            byte[] buffer = new byte[16 * 1024];
            int read;
            while ((read = in.read(buffer)) != -1) out.write(buffer, 0, read);
            return out.toByteArray();
        } finally {
            connection.disconnect();
        }
    }

    /** "0.3.40" against "0.3.39": numbers compared part by part. */
    static boolean newer(String candidate, String current) {
        String[] a = candidate.split("[.-]");
        String[] b = current.split("[.-]");
        for (int i = 0; i < Math.max(a.length, b.length); i++) {
            int x = i < a.length ? number(a[i]) : 0;
            int y = i < b.length ? number(b[i]) : 0;
            if (x != y) return x > y;
        }
        return false;
    }

    private static int number(String part) {
        try {
            return Integer.parseInt(part.replaceAll("\\D.*", ""));
        } catch (NumberFormatException notANumber) {
            return 0;
        }
    }
}
