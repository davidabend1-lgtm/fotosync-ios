/* -*-  mode:c; tab-width:8; c-basic-offset:8; indent-tabs-mode:nil;  -*- */
/*
   Copyright (C) 2019 by Ronnie Sahlberg <ronniesahlberg@gmail.com>

   This program is free software; you can redistribute it and/or modify
   it under the terms of the GNU Lesser General Public License as published by
   the Free Software Foundation; either version 2.1 of the License, or
   (at your option) any later version.

   This program is distributed in the hope that it will be useful,
   but WITHOUT ANY WARRANTY; without even the implied warranty of
   MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
   GNU Lesser General Public License for more details.

   You should have received a copy of the GNU Lesser General Public License
   along with this program; if not, see <http://www.gnu.org/licenses/>.
*/
#ifdef HAVE_CONFIG_H
#include "config.h"
#endif

#ifdef HAVE_STDINT_H
#include <stdint.h>
#endif

#ifdef HAVE_ARPA_INET_H
#include <arpa/inet.h>
#endif 

#include <stdio.h>
#include <string.h>

#include "compat.h"

#include "portable-endian.h"
#include "aes.h"

#ifdef __APPLE__
#include <stdlib.h>
#include <CommonCrypto/CommonCryptor.h>

/* Grösse der Stücke für CommonCrypto (vermeidet grosse Zwischenpuffer). */
#define FOTONEST_CHUNK (64 * 1024)

/* CBC-MAC: y = E(... E(E(y ^ P1) ^ P2) ...), letzter Block mit Nullen aufgefüllt.
 * Entspricht einer CBC-Verschlüsselung mit IV = y; das Ergebnis ist der letzte Block.
 * Gibt 0 bei Erfolg zurück, sonst bleibt y unverändert und der langsame Weg wird genommen. */
static int fotonest_cbc_mac(const unsigned char *key, unsigned char *y,
                            const unsigned char *p, size_t plen)
{
        CCCryptorRef ref = NULL;
        unsigned char iv[16];
        unsigned char *in, *out;
        size_t done = 0;
        int rc = -1;

        in = malloc(FOTONEST_CHUNK);
        out = malloc(FOTONEST_CHUNK);
        if (in == NULL || out == NULL) {
                goto finished;
        }
        memcpy(iv, y, 16);
        if (CCCryptorCreateWithMode(kCCEncrypt, kCCModeCBC, kCCAlgorithmAES, ccNoPadding,
                                    iv, key, 16, NULL, 0, 0, 0, &ref) != kCCSuccess) {
                goto finished;
        }
        while (done < plen) {
                size_t n = plen - done;
                size_t padded, moved = 0;
                if (n > FOTONEST_CHUNK) {
                        n = FOTONEST_CHUNK;
                }
                padded = (n + 15) & ~(size_t)15;
                memcpy(in, p + done, n);
                if (padded > n) {
                        memset(in + n, 0, padded - n);
                }
                if (CCCryptorUpdate(ref, in, padded, out, padded, &moved) != kCCSuccess
                    || moved != padded) {
                        goto finished;
                }
                memcpy(iv, out + padded - 16, 16);
                done += n;
        }
        memcpy(y, iv, 16);
        rc = 0;
finished:
        if (ref) {
                CCCryptorRelease(ref);
        }
        free(in);
        free(out);
        return rc;
}

/* CTR-Verschlüsselung der Nutzdaten ab Zähler 1 (Zähler big-endian in den letzten Bytes). */
static int fotonest_ctr(const unsigned char *key, const unsigned char *nonce, size_t nlen,
                        unsigned char *p, size_t plen)
{
        CCCryptorRef ref = NULL;
        unsigned char ctr[16];
        unsigned char *out;
        size_t done = 0;
        int rc = -1;

        if (nlen > 13) {
                return -1;
        }
        memset(ctr, 0, 16);
        ctr[0] = (15 - nlen - 1) & 0x07;
        memcpy(&ctr[1], nonce, nlen);
        ctr[15] = 1;

        out = malloc(FOTONEST_CHUNK);
        if (out == NULL) {
                return -1;
        }
        if (CCCryptorCreateWithMode(kCCEncrypt, kCCModeCTR, kCCAlgorithmAES, ccNoPadding,
                                    ctr, key, 16, NULL, 0, 0, kCCModeOptionCTR_BE, &ref) != kCCSuccess) {
                goto finished;
        }
        while (done < plen) {
                size_t n = plen - done, moved = 0;
                if (n > FOTONEST_CHUNK) {
                        n = FOTONEST_CHUNK;
                }
                if (CCCryptorUpdate(ref, p + done, n, out, n, &moved) != kCCSuccess
                    || moved != n) {
                        goto finished;
                }
                memcpy(p + done, out, n);
                done += n;
        }
        rc = 0;
finished:
        if (ref) {
                CCCryptorRelease(ref);
        }
        free(out);
        return rc;
}
#endif

static void aes_ccm_generate_b0(unsigned char *nonce, size_t nlen,
                                size_t alen, size_t plen, size_t mlen,
                                unsigned char *buf)
{
        uint32_t len;

        memset(buf, 0, 16);
        if (alen) {
                buf[0] |= 0x40;                   /* Adata */
        }
        buf[0] |= (((mlen - 2) / 2) << 3) & 0x38; /* M' */
        buf[0] |= (15 - nlen - 1) & 0x07;         /* L' */

        len = htobe32((uint32_t)plen);
        memcpy(&buf[12], &len, 4);
        memcpy(&buf[1], nonce, nlen);
}

static inline void bxory(unsigned char *b, unsigned char *y, size_t num)
{
        int i;

        for(i = 0; i < (int)num; i++) {
                b[i] = b[i] ^ y[i];
        }
}

static void ccm_generate_T(unsigned char *key,
                           unsigned char *nonce, size_t nlen,
                           unsigned char *aad, size_t alen,
                           unsigned char *p, size_t plen,
                           unsigned char *m, size_t mlen)
{
        unsigned char b[16] _U_, y[16]_U_;
        uint16_t l;

        aes_ccm_generate_b0(nonce, nlen, alen, plen, mlen, &b[0]);
        AES128_ECB_encrypt(b, key, y);

        /* Create Aad */
        if (alen) {
                /* First block */
                memset(b, 0, 16);
                l = htobe16((uint16_t)alen);
                memcpy(b, &l, 2);

                l = (alen > 14) ? 14 : (uint16_t)alen;
                memcpy(&b[2], aad, l);
                aad  += l;
                alen -= l;

                bxory(b, y, 16);
                AES128_ECB_encrypt(b, key, y);

                while (alen) {
                        memset(b, 0, 16);
                        l = (alen > 16) ? 16 : (uint16_t)alen;
                        memcpy(b, aad, l);
                        aad  += l;
                        alen -= l;

                        bxory(b, y, 16);
                        AES128_ECB_encrypt(b, key, y);
                }
        }

        /* Create Payload */
#ifdef __APPLE__
        /* FotoNest: CBC-MAC über die Nutzdaten mit CommonCrypto (Hardware-AES) statt
         * Block für Block mit neuer Schlüsselaufbereitung. Ergebnis ist identisch. */
        if (plen && fotonest_cbc_mac(key, y, p, plen) == 0) {
                plen = 0;
        }
#endif
        while (plen) {
                memset(b, 0, 16);
                l = (plen > 16) ? 16 : (uint16_t)plen;
                memcpy(b, p, l);
                p    += l;
                plen -= l;

                bxory(b, y, 16);
                AES128_ECB_encrypt(b, key, y);
        }

        memcpy(m, y, mlen);
}

static void ccm_generate_s(unsigned char *key, unsigned char *nonce, size_t nlen,
                           size_t plen, int i, unsigned char *s)
{
        uint32_t l;

        memset(s, 0, 16);
        s[0] |= (15 - nlen - 1) & 0x07;

        l = htobe32(i);
        memcpy(&s[12], &l, 4);

        memcpy(&s[1], nonce, nlen);

        AES128_ECB_encrypt(s, key, s);
}

static void aes_ccm_crypt(unsigned char *key,
                          unsigned char *nonce, size_t nlen,
                          unsigned char *p, size_t plen)
{
        int j;
        size_t l;
        unsigned char s[16] _U_;

#ifdef __APPLE__
        /* FotoNest: CTR-Modus in einem Rutsch mit CommonCrypto. */
        if (plen && fotonest_ctr(key, nonce, nlen, p, plen) == 0) {
                return;
        }
#endif
        j = 0;
        while (plen) {
                l = (plen > 16) ? 16 : plen;
                ccm_generate_s(key, nonce, nlen, plen, j + 1, &s[0]);
                bxory(&p[j * 16], &s[0], l);

                j++;
                plen -= l;
        }
}

void aes128ccm_encrypt(unsigned char *key,
                       unsigned char *nonce, size_t nlen,
                       unsigned char *aad, size_t alen,
                       unsigned char *p, size_t plen,
                       unsigned char *m, size_t mlen)
{
        unsigned char s[16] _U_;

        ccm_generate_T(key, nonce, nlen, aad, alen, p, plen, m, mlen);
        ccm_generate_s(key, nonce, nlen, plen, 0, &s[0]);
        bxory(m, &s[0], mlen);

        aes_ccm_crypt(key, nonce, nlen, p, plen);
}

int aes128ccm_decrypt(unsigned char *key,
                      unsigned char *nonce, size_t nlen,
                      unsigned char *aad, size_t alen,
                      unsigned char *p, size_t plen,
                      unsigned char *m, size_t mlen)
{
        unsigned char s[16] _U_;
        unsigned char tmp[16];

        aes_ccm_crypt(key, nonce, nlen, p, plen);

        ccm_generate_T(key, nonce, nlen, aad, alen, p, plen, tmp, mlen);
        ccm_generate_s(key, nonce, nlen, plen, 0, &s[0]);
        bxory(tmp, &s[0], mlen);

        return memcmp(tmp, m, mlen);
}
