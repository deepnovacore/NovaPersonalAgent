# libnova_llm.so finds these by name through JNI: keep their names and members in shrunk release builds.
-keep class com.nova.nova_local_ai.LlamaNative { *; }
-keep class com.nova.nova_local_ai.LlamaException { <init>(java.lang.String, java.lang.String); }
-keep interface com.nova.nova_local_ai.LlamaSink { *; }
-keep class * implements com.nova.nova_local_ai.LlamaSink {
    void text(byte[]);
    void reasoning(byte[]);
    void picture(int, int);
}
