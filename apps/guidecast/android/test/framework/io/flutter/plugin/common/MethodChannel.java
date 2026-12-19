package io.flutter.plugin.common;

public abstract class MethodChannel {
    public interface Result {
        void success(Object value);
        void error(String code, String message, Object details);
        void notImplemented();
    }
    public abstract void invokeMethod(String name, Object arguments, Result result);
}
