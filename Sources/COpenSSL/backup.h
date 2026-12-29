// Linux exercises the same AES-256-GCM wire format as CryptoKit. All cipher
// and password derivation operations use the project's existing libcrypto.
#include <openssl/evp.h>

static inline int rp_backup_derive(const char *password, int length, const unsigned char *salt,
                                    int saltLength, int iterations, unsigned char *out) {
    return PKCS5_PBKDF2_HMAC(password, length, salt, saltLength, iterations, EVP_sha256(), 32, out);
}

static inline int rp_backup_gcm(int sealing, const unsigned char *key, const unsigned char *nonce,
                               const unsigned char *aad, int aadLength, const unsigned char *bytes,
                               int count, unsigned char *output, unsigned char *tag) {
    EVP_CIPHER_CTX *ctx = EVP_CIPHER_CTX_new();
    if (!ctx) return 0;
    int chunk = 0, final = 0;
    int ok = EVP_CipherInit_ex(ctx, EVP_aes_256_gcm(), NULL, key, nonce, sealing) == 1
        && EVP_CipherUpdate(ctx, NULL, &chunk, aad, aadLength) == 1
        && EVP_CipherUpdate(ctx, output, &chunk, bytes, count) == 1
        && (sealing || EVP_CIPHER_CTX_ctrl(ctx, EVP_CTRL_GCM_SET_TAG, 16, tag) == 1)
        && EVP_CipherFinal_ex(ctx, output + chunk, &final) == 1
        && chunk + final == count
        && (!sealing || EVP_CIPHER_CTX_ctrl(ctx, EVP_CTRL_GCM_GET_TAG, 16, tag) == 1);
    EVP_CIPHER_CTX_free(ctx);
    return ok;
}
