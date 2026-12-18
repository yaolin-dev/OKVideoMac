package com.okvideomac.dexbridge;

import org.json.JSONArray;
import org.json.JSONObject;

import java.util.ArrayList;
import java.util.Collections;
import java.util.List;
import java.util.Objects;
import java.util.concurrent.locks.ReentrantReadWriteLock;
import java.util.function.Consumer;

/**
 * Applies one TVBox configuration's host aliases without merging them into
 * another configuration. A read lease remains held for the full Spider call,
 * so a configuration switch cannot replace the process-global CatVod DNS map
 * while an invocation is still resolving upstream hosts.
 */
final class ConfigurationHostPolicy {
    private final ReentrantReadWriteLock lock =
            new ReentrantReadWriteLock(true);
    private final Consumer<List<String>> replaceHosts;
    private final Consumer<ConfigurationNetworkPolicy> replaceNetwork;
    private String activeConfigurationID = "";
    private List<String> activeHosts = Collections.emptyList();
    private ConfigurationNetworkPolicy activeNetwork = ConfigurationNetworkPolicy.SYSTEM;
    private boolean valid = true;

    ConfigurationHostPolicy(Consumer<List<String>> replaceHosts) {
        this(replaceHosts, network -> { });
    }

    ConfigurationHostPolicy(Consumer<List<String>> replaceHosts, Consumer<ConfigurationNetworkPolicy> replaceNetwork) {
        this.replaceHosts = Objects.requireNonNull(replaceHosts);
        this.replaceNetwork = Objects.requireNonNull(replaceNetwork);
    }

    Lease acquire(JSONObject payload) throws InterruptedException {
        String configurationID = required(payload, "configurationID");
        List<String> hosts = hostMappings(payload.optJSONArray("hosts"));
        return acquire(configurationID, hosts, ConfigurationNetworkPolicy.fromRequest(payload));
    }

    Lease acquire(String configurationID, List<String> hosts) throws InterruptedException {
        return acquire(configurationID, hosts, ConfigurationNetworkPolicy.SYSTEM);
    }

    Lease acquire(String configurationID, List<String> hosts, ConfigurationNetworkPolicy network) throws InterruptedException {
        hosts = Collections.unmodifiableList(new ArrayList<>(hosts));
        // A provider can await its own HTTP callback while holding a read
        // lease. Let that same configuration reenter even if another source's
        // writer is queued; otherwise the callback and source switch deadlock.
        if (!lock.readLock().tryLock()) lock.readLock().lockInterruptibly();
        if (matches(configurationID, hosts, network)) {
            return new Lease(lock);
        }
        lock.readLock().unlock();
        if (lock.getReadHoldCount() != 0) {
            throw new IllegalStateException("Cannot change network policy inside an active provider call");
        }

        if (!lock.writeLock().tryLock(5, java.util.concurrent.TimeUnit.SECONDS)) {
            throw new IllegalStateException("Previous provider network operation is still active; retry");
        }
        try {
            if (!matches(configurationID, hosts, network)) {
                valid = false;
                try {
                    replaceHosts.accept(hosts);
                    replaceNetwork.accept(network);
                } catch (RuntimeException error) {
                    try {
                        replaceHosts.accept(activeHosts);
                        replaceNetwork.accept(activeNetwork);
                        valid = true;
                    } catch (RuntimeException rollback) { error.addSuppressed(rollback); }
                    throw error;
                }
                activeConfigurationID = configurationID;
                activeHosts = hosts;
                activeNetwork = network;
                valid = true;
            }
            // Downgrade atomically: no different configuration can replace
            // the DNS map between applying it and starting this invocation.
            lock.readLock().lock();
            return new Lease(lock);
        } finally {
            lock.writeLock().unlock();
        }
    }

    private boolean matches(String configurationID, List<String> hosts, ConfigurationNetworkPolicy network) {
        return valid && activeConfigurationID.equals(configurationID)
                && activeHosts.equals(hosts) && activeNetwork.equals(network);
    }

    static List<String> hostMappings(JSONArray values) {
        if (values == null || values.length() == 0) {
            return Collections.emptyList();
        }
        ArrayList<String> result = new ArrayList<>(values.length());
        for (int index = 0; index < values.length(); index++) {
            Object value = values.opt(index);
            if (value instanceof String) result.add((String) value);
        }
        return Collections.unmodifiableList(result);
    }

    private static String required(JSONObject payload, String name) {
        String value = payload == null
                ? "" : payload.optString(name, "").trim();
        if (value.isEmpty()) {
            throw new IllegalArgumentException("Missing " + name);
        }
        return value;
    }

    static final class Lease implements AutoCloseable {
        private final ReentrantReadWriteLock lock;
        private boolean closed;

        private Lease(ReentrantReadWriteLock lock) {
            this.lock = lock;
        }

        @Override
        public void close() {
            if (closed) return;
            closed = true;
            lock.readLock().unlock();
        }
    }
}
