package com.okvideomac.dexbridge;

import java.lang.reflect.InvocationTargetException;
import java.lang.reflect.Method;

/** Preserve provider exception types across the optional package bootstrap. */
final class ProviderReflection {
    static Object invoke(Method method, Object receiver, Object... arguments) throws Exception {
        try { return method.invoke(receiver, arguments); }
        catch (InvocationTargetException wrapper) {
            Throwable cause = wrapper.getCause();
            if (cause instanceof Exception) throw (Exception) cause;
            if (cause instanceof Error) throw (Error) cause;
            throw wrapper;
        }
    }
}
