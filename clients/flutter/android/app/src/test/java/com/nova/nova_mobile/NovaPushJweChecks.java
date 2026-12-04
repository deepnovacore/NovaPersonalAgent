package com.nova.nova_mobile;

import java.security.GeneralSecurityException;
import java.util.Arrays;
import java.util.Base64;

/** JVM contract check of the Android notice core: `open key compact plaintext` or `reject key compact`. */
public final class NovaPushJweChecks {
    public static void main(String[] args) throws Exception {
        byte[] key = Base64.getUrlDecoder().decode(args[1]);
        if (args[0].equals("reject")) {
            try { NovaPushJwe.open(key, args[2]); throw new AssertionError("accepted: " + args[3]); }
            catch (GeneralSecurityException expected) { return; }
        }
        byte[] result = NovaPushJwe.open(key, args[2]);
        if (!Arrays.equals(result, Base64.getUrlDecoder().decode(args[3]))) throw new AssertionError("plaintext mismatch: " + args[4]);
        String[] parts = args[2].split("\\.", -1);
        byte[] iv = Base64.getUrlDecoder().decode(parts[2]);
        try { NovaPushJwe.decrypt(key, parts[0], Arrays.copyOf(iv, 11), Base64.getUrlDecoder().decode(parts[3]), Base64.getUrlDecoder().decode(parts[4])); throw new AssertionError("invalid IV accepted"); }
        catch (GeneralSecurityException expected) { }
    }
}
