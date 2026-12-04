package com.nova.nova_mobile;

import java.nio.charset.StandardCharsets;
import java.security.GeneralSecurityException;
import java.util.Base64;
import javax.crypto.Cipher;
import javax.crypto.spec.GCMParameterSpec;
import javax.crypto.spec.SecretKeySpec;

/** Platform-independent authenticated-decryption core, shared by Android and JVM contract checks. */
public final class NovaPushJwe {
    private NovaPushJwe() {}
    /** The two spellings of the one header senders use (12-hub-spec §2.7.1). */
    private static final String[] HEADERS = {"{\"alg\":\"dir\",\"enc\":\"A256GCM\"}", "{\"enc\":\"A256GCM\",\"alg\":\"dir\"}"};
    /** A compact JWE dir/A256GCM of at most 3000 bytes: its plaintext, or an exception for anything else. */
    public static byte[] open(byte[] key, String compact) throws GeneralSecurityException {
        if (compact.length() > 3000) throw new GeneralSecurityException("invalid_jwe");
        String[] parts = compact.split("\\.", -1);
        if (parts.length != 5 || !parts[1].isEmpty()) throw new GeneralSecurityException("invalid_jwe");
        try {
            Base64.Decoder d = Base64.getUrlDecoder();
            String header = new String(d.decode(parts[0]), StandardCharsets.UTF_8);
            if (!header.equals(HEADERS[0]) && !header.equals(HEADERS[1])) throw new GeneralSecurityException("invalid_jwe");
            return decrypt(key, parts[0], d.decode(parts[2]), d.decode(parts[3]), d.decode(parts[4]));
        } catch (IllegalArgumentException e) { throw new GeneralSecurityException("invalid_jwe"); }
    }
    public static byte[] decrypt(byte[] key, String header, byte[] iv, byte[] ciphertext, byte[] tag) throws GeneralSecurityException {
        if (key.length != 32 || iv.length != 12 || tag.length != 16 || header.length() > 256 || ciphertext.length > 3000) {
            throw new GeneralSecurityException("invalid_jwe");
        }
        byte[] sealed = new byte[ciphertext.length + tag.length];
        System.arraycopy(ciphertext, 0, sealed, 0, ciphertext.length);
        System.arraycopy(tag, 0, sealed, ciphertext.length, tag.length);
        Cipher cipher = Cipher.getInstance("AES/GCM/NoPadding");
        cipher.init(Cipher.DECRYPT_MODE, new SecretKeySpec(key, "AES"), new GCMParameterSpec(128, iv));
        cipher.updateAAD(header.getBytes(StandardCharsets.US_ASCII));
        return cipher.doFinal(sealed);
    }
}
