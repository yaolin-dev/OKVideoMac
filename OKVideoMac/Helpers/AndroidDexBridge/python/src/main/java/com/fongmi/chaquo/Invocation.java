package com.fongmi.chaquo;

import androidx.annotation.Keep;
import com.chaquo.python.PyObject;
import com.github.catvod.utils.CallTimeout;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.function.BooleanSupplier;

/** Cooperative Python bytecode cancellation; native extension calls may finish later. */
@Keep
public final class Invocation {
    private final AtomicBoolean expired = new AtomicBoolean();
    private final BooleanSupplier closed;

    private Invocation(BooleanSupplier closed) { this.closed = closed; }

    public void check() {
        if (expired.get()) throw new IllegalStateException("Python call timed out");
        if (closed.getAsBoolean() || Thread.currentThread().isInterrupted()) {
            throw new IllegalStateException("Python call cancelled");
        }
    }

    static PyObject call(PyObject app, String method, long milliseconds, BooleanSupplier closed, Object... args) {
        Invocation guard = new Invocation(closed);
        Object[] parameters = new Object[args.length + 2];
        parameters[0] = guard;
        parameters[1] = method;
        System.arraycopy(args, 0, parameters, 2, args.length);
        try (CallTimeout timeout = new CallTimeout(milliseconds)) {
            Runnable leave = timeout.enter();
            timeout.start(() -> guard.expired.set(true));
            try { return app.callAttr("checked_call", parameters); }
            finally { leave.run(); }
        }
    }
}
