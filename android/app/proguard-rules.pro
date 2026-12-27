# Keep the JNI bridge class and all native method declarations intact under R8 minification.
-keep class local.example.raavu.engine.NativeEngine {
    native <methods>;
    public <methods>;
}
