package com.github.catvod.net;

import androidx.annotation.NonNull;

import com.github.catvod.bean.Doh;
import com.github.catvod.utils.Util;

import java.net.InetAddress;
import java.net.UnknownHostException;
import java.util.Collections;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.stream.Collectors;
import java.util.function.Supplier;

import okhttp3.Dns;
import okhttp3.HttpUrl;
import okhttp3.OkHttpClient;
import okhttp3.dnsoverhttps.DnsOverHttps;

public class OkDns implements Dns {

    private volatile Map<String, String> map;
    private volatile DnsOverHttps doh;
    private volatile Supplier<Doh> supplier;

    public OkDns() {
        this.map = Collections.emptyMap();
    }

    public synchronized void setDoh(Doh item) {
        HttpUrl url = item == null ? null : HttpUrl.parse(item.getUrl());
        this.doh = url == null ? null : new DnsOverHttps.Builder().client(new OkHttpClient()).url(url).bootstrapDnsHosts(item.getHosts()).build();
        this.supplier = null;
    }

    public synchronized void setDoh(Supplier<Doh> supplier) {
        this.supplier = supplier;
    }

    private synchronized void initDoh(Supplier<Doh> supplier) {
        if (supplier != this.supplier) return;
        setDoh(supplier.get());
    }

    public synchronized void clear() {
        map = Collections.emptyMap();
    }

    public synchronized void addAll(List<String> hosts) {
        HashMap<String, String> updated = new HashMap<>(map);
        updated.putAll(parse(hosts));
        map = Collections.unmodifiableMap(updated);
    }

    /** Atomically replaces aliases when the active TVBox configuration changes. */
    public synchronized void replaceAll(List<String> hosts) {
        map = Collections.unmodifiableMap(parse(hosts));
    }

    private static Map<String, String> parse(List<String> hosts) {
        return hosts.stream().filter(Objects::nonNull).map(host -> host.split("=", 2)).filter(splits -> splits.length == 2).collect(Collectors.toMap(s -> s[0].trim(), s -> s[1].trim(), (oldHost, newHost) -> newHost));
    }

    private String get(String hostname) {
        Map<String, String> snapshot = map;
        String target = snapshot.get(hostname);
        if (target != null) return target;
        for (Map.Entry<String, String> entry : snapshot.entrySet()) if (Util.containOrMatch(hostname, entry.getKey())) return entry.getValue();
        return hostname;
    }

    @NonNull
    @Override
    public List<InetAddress> lookup(@NonNull String hostname) throws UnknownHostException {
        Supplier<Doh> pending = supplier;
        if (pending != null) initDoh(pending);
        Dns selected = doh;
        return (selected != null ? selected : Dns.SYSTEM).lookup(get(hostname));
    }
}
