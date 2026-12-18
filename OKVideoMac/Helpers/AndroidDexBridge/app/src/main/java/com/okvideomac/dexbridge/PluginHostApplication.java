package com.okvideomac.dexbridge;

import android.app.Application;
import android.content.Context;
import android.content.ComponentCallbacks;
import android.content.pm.ApplicationInfo;
import android.content.pm.PackageInfo;
import android.content.pm.PackageManager;
import android.os.Build;

/**
 * Plugin-facing FongMi host metadata, backed by this process's real Application.
 * No second APK/engine, file migration, UID substitution or certificate substitution.
 * Keep the OS/bridge on its real context; only pass this view across the plugin boundary.
 */
final class PluginHostApplication extends Application {
    static final String PACKAGE_NAME = "com.fongmi.android.tv";
    static final String VERSION_NAME = "5.8.9";
    static final int VERSION_CODE = 589;
    private final Application host;
    private final PackageManager packages;

    PluginHostApplication(Application host) {
        this.host = host;
        attachBaseContext(host);
        packages = new HostPackages(host.getPackageManager());
    }

    /**
     * Android can call back into a supplied Context (Toast is one example).
     * Those calls are OS operations and must observe the installed identity.
     * Inspect only the immediate effective caller; a deeper plugin frame must
     * never make a framework call report the compatibility identity.
     */
    private boolean frameworkQuery() {
        String boundary = PluginHostApplication.class.getName();
        for (StackTraceElement frame : new Throwable().getStackTrace()) {
            String name = frame.getClassName();
            if (name.equals(boundary) || name.startsWith(boundary + "$")) continue;
            if (name.startsWith("java.lang.reflect.") || name.startsWith("jdk.internal.reflect.")
                    || name.startsWith("sun.reflect.")) continue;
            return name.startsWith("android.") || name.startsWith("com.android.") || name.startsWith("androidx.");
        }
        return true;
    }

    @Override public String getPackageName() { return frameworkQuery() ? host.getPackageName() : PACKAGE_NAME; }
    @Override public Context getApplicationContext() { return this; }
    @Override public ApplicationInfo getApplicationInfo() { return frameworkQuery() ? host.getApplicationInfo() : metadata(host.getApplicationInfo()); }
    @Override public PackageManager getPackageManager() { return frameworkQuery() ? host.getPackageManager() : packages; }
    @Override public void registerActivityLifecycleCallbacks(ActivityLifecycleCallbacks callback) {
        host.registerActivityLifecycleCallbacks(callback);
    }
    @Override public void unregisterActivityLifecycleCallbacks(ActivityLifecycleCallbacks callback) {
        host.unregisterActivityLifecycleCallbacks(callback);
    }
    @Override public void registerComponentCallbacks(ComponentCallbacks callback) { host.registerComponentCallbacks(callback); }
    @Override public void unregisterComponentCallbacks(ComponentCallbacks callback) { host.unregisterComponentCallbacks(callback); }

    private boolean isSelf(String name) { return PACKAGE_NAME.equals(name) || host.getPackageName().equals(name); }
    private String realPackage(String name) { return isSelf(name) ? host.getPackageName() : name; }
    private CharSequence label() {
        return "zh".equals(host.getResources().getConfiguration().getLocales().get(0).getLanguage()) ? "影视" : "TV";
    }
    private ApplicationInfo metadata(ApplicationInfo original) {
        ApplicationInfo info = new ApplicationInfo(original);
        info.packageName = PACKAGE_NAME;
        info.labelRes = 0;
        info.nonLocalizedLabel = label();
        return info;
    }
    private PackageInfo metadata(PackageInfo original) {
        // Do not mutate PackageManager caches. Only change descriptive fields on a copy.
        android.os.Parcel parcel = android.os.Parcel.obtain();
        PackageInfo info;
        try {
            original.writeToParcel(parcel, 0);
            parcel.setDataPosition(0);
            info = PackageInfo.CREATOR.createFromParcel(parcel);
        } finally { parcel.recycle(); }
        info.packageName = PACKAGE_NAME;
        info.versionName = VERSION_NAME;
        info.versionCode = VERSION_CODE;
        if (Build.VERSION.SDK_INT >= 28) info.setLongVersionCode(VERSION_CODE);
        if (info.applicationInfo != null) info.applicationInfo = metadata(info.applicationInfo);
        return info;
    }
    private final class HostPackages extends DelegatingPackageManager {
        HostPackages(PackageManager base) { super(base); }
        @Override public PackageInfo getPackageInfo(String name, int flags) throws NameNotFoundException {
            PackageInfo info = delegate.getPackageInfo(realPackage(name), flags);
            return isSelf(name) && !frameworkQuery() ? metadata(info) : info;
        }
        @Override public PackageInfo getPackageInfo(String name, PackageInfoFlags flags) throws NameNotFoundException {
            PackageInfo info = delegate.getPackageInfo(realPackage(name), flags);
            return isSelf(name) && !frameworkQuery() ? metadata(info) : info;
        }
        @Override public PackageInfo getPackageInfo(android.content.pm.VersionedPackage name, int flags) throws NameNotFoundException {
            if (isSelf(name.getPackageName())) return getPackageInfo(name.getPackageName(), flags);
            return delegate.getPackageInfo(name, flags);
        }
        @Override public PackageInfo getPackageInfo(android.content.pm.VersionedPackage name, PackageInfoFlags flags) throws NameNotFoundException {
            if (isSelf(name.getPackageName())) return getPackageInfo(name.getPackageName(), flags);
            return delegate.getPackageInfo(name, flags);
        }
        @Override public ApplicationInfo getApplicationInfo(String name, int flags) throws NameNotFoundException {
            ApplicationInfo info = delegate.getApplicationInfo(realPackage(name), flags);
            return isSelf(name) && !frameworkQuery() ? metadata(info) : info;
        }
        @Override public ApplicationInfo getApplicationInfo(String name, ApplicationInfoFlags flags) throws NameNotFoundException {
            ApplicationInfo info = delegate.getApplicationInfo(realPackage(name), flags);
            return isSelf(name) && !frameworkQuery() ? metadata(info) : info;
        }
        @Override public CharSequence getApplicationLabel(ApplicationInfo info) {
            if (!isSelf(info.packageName)) return delegate.getApplicationLabel(info);
            return frameworkQuery() ? delegate.getApplicationLabel(host.getApplicationInfo()) : label();
        }
        @Override public int checkPermission(String permission, String name) {
            return delegate.checkPermission(permission, realPackage(name));
        }
        @Override public int getPackageUid(String name, PackageInfoFlags flags) throws NameNotFoundException {
            return delegate.getPackageUid(realPackage(name), flags);
        }
        @Override public int getPackageUid(String name, int flags) throws NameNotFoundException {
            return delegate.getPackageUid(realPackage(name), flags);
        }
    }
}
