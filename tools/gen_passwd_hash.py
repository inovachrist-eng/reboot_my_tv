#!/usr/bin/env python3
"""Genere une ligne 'tvbox:$6$...' (SHA-512 crypt compatible glibc chpasswd -e).

Usage:
  python tools/gen_passwd_hash.py --out E:\\tv98_passwd_hash
  (lit le mot de passe en mode masque via getpass, ou depuis stdin si --stdin)
"""
from __future__ import annotations

import argparse
import getpass
import hashlib
import secrets
import sys
from pathlib import Path

B64 = "./0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz"


def sha512_crypt(password: str, salt: str) -> str:
    """Implementation pure Python de glibc SHA-512 crypt ($6$, 5000 rounds)."""
    p = password.encode("utf-8")
    s = salt.encode("ascii")[:16]

    b = hashlib.sha512(p + s + p).digest()

    a_ctx = hashlib.sha512(p + s)
    plen = len(p)
    while plen > 64:
        a_ctx.update(b)
        plen -= 64
    a_ctx.update(b[:plen])

    n = len(p)
    while n > 0:
        a_ctx.update(b if (n & 1) else p)
        n >>= 1
    a = a_ctx.digest()

    dp_ctx = hashlib.sha512()
    for _ in range(len(p)):
        dp_ctx.update(p)
    dp = dp_ctx.digest()
    p_seq = (dp * ((len(p) // 64) + 1))[: len(p)]

    ds_ctx = hashlib.sha512()
    for _ in range(16 + a[0]):
        ds_ctx.update(s)
    ds = ds_ctx.digest()
    s_seq = (ds * ((len(s) // 64) + 1))[: len(s)]

    c = a
    for i in range(5000):
        ctx = hashlib.sha512()
        ctx.update(p_seq if (i & 1) else c)
        if i % 3:
            ctx.update(s_seq)
        if i % 7:
            ctx.update(p_seq)
        ctx.update(c if (i & 1) else p_seq)
        c = ctx.digest()

    def enc(b2: int, b1: int, b0: int, count: int) -> str:
        val = (b2 << 16) | (b1 << 8) | b0
        return "".join(B64[(val >> (6 * k)) & 0x3F] for k in range(count))

    order = [
        (0, 21, 42), (22, 43, 1), (44, 2, 23), (3, 24, 45), (25, 46, 4),
        (47, 5, 26), (6, 27, 48), (28, 49, 7), (50, 8, 29), (9, 30, 51),
        (31, 52, 10), (53, 11, 32), (12, 33, 54), (34, 55, 13), (56, 14, 35),
        (15, 36, 57), (37, 58, 16), (59, 17, 38), (18, 39, 60), (40, 61, 19),
        (62, 20, 41),
    ]
    out = "".join(enc(c[i], c[j], c[k], 4) for i, j, k in order) + enc(0, 0, c[63], 2)
    return f"$6${s.decode('ascii')}${out}"


def self_test() -> None:
    """Verifie l'implementation contre le vecteur officiel glibc (Ulrich Drepper)."""
    expected = (
        "$6$saltstring$"
        "svn8UoSVapNtMuq1ukKS4tPQd8iKwSMHWjl/O817G3uBnIFNjnQJuesI68u4OTLiBFdcbYEdFCoEOfaS35inz1"
    )
    actual = sha512_crypt("Hello world!", "saltstring")
    if actual != expected:
        raise AssertionError(f"SHA-512 crypt mismatch:\n  got:      {actual}\n  expected: {expected}")


def main() -> int:
    parser = argparse.ArgumentParser(description="Genere un fichier tv98_passwd_hash ($6$).")
    parser.add_argument("--user", default="tvbox", help="Nom d'utilisateur Linux (defaut: tvbox)")
    parser.add_argument("--stdin", action="store_true", help="Lire le mot de passe depuis stdin")
    parser.add_argument("--out", help="Chemin du fichier de sortie (ex: E:\\tv98_passwd_hash)")
    parser.add_argument("--self-test", action="store_true", help="Executer le test officiel glibc et quitter")
    args = parser.parse_args()

    self_test()
    if args.self_test:
        print("SHA-512 crypt self-test OK (vecteur officiel glibc valide).")
        return 0

    if args.stdin:
        pw = sys.stdin.read().rstrip("\r\n")
    else:
        pw = getpass.getpass(f"Mot de passe pour '{args.user}' (console TV + sudo) : ")
        pw2 = getpass.getpass("Confirmez le mot de passe : ")
        if pw != pw2:
            print("ERREUR : les deux mots de passe ne correspondent pas.", file=sys.stderr)
            return 1

    if not pw:
        print("ERREUR : mot de passe vide refuse.", file=sys.stderr)
        return 1

    salt = "".join(secrets.choice(B64) for _ in range(16))
    line = f"{args.user}:{sha512_crypt(pw, salt)}"

    if args.out:
        out_path = Path(args.out)
        out_path.write_text(line + "\n", encoding="utf-8", newline="\n")
        print(f"OK : hash SHA-512 enregistre dans {out_path} (sera applique puis supprime au 1er boot).")
    else:
        print(line)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
