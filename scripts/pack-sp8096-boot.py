#!/usr/bin/env python3
"""Pack and sign an SP8096 Android v0 boot image with VerifiedBoot v1 (no stock image required)."""

import argparse
import hashlib
import struct
import sys
from pathlib import Path

from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import padding

PAGE_SIZE = 4096
KERNEL_ADDR = 0x80008000
RAMDISK_ADDR = 0x81000000
SECOND_ADDR = 0x80F00000
TAGS_ADDR = 0x80000100
OS_VERSION = 0x0E04090C

DEFAULT_CMDLINE = (
    "console=ttyHSL0,115200,n8 androidboot.console=ttyHSL0 "
    "androidboot.hardware=qcom user_debug=31 msm_rtb.filter=0x237 "
    "ehci-hcd.park=3 lpm_levels.sleep_disabled=1 cma=32M@0-0xffffffff "
    "msm-restart.download_mode=0 ramoops.mem_address=0x91700000 "
    "ramoops.mem_size=0x00100000 ramoops.record_size=0x8000 "
    "ramoops.console_size=0x80000 log_buf_len=4M usbcore.usbfs_memory_mb=32 "
    "usbhid.quirks=0x046D:0x0867:0x20000000 buildvariant=user"
)

DEFAULT_EXTRA_CMDLINE = (
    "console=ttyMSM0,115200n8 earlycon=msm_serial_dm,0x075b0000 "
    "ignore_loglevel androidboot.selinux=permissive "
    "androidboot.boot_devices=soc/7464900.sdhci loop.max_part=7"
)


def align(n: int, page: int = PAGE_SIZE) -> int:
    return ((n + page - 1) // page) * page


def der_len(n: int) -> bytes:
    if n < 0x80:
        return bytes([n])
    if n < 0x100:
        return bytes([0x81, n])
    if n < 0x10000:
        return bytes([0x82, (n >> 8) & 0xFF, n & 0xFF])
    raise ValueError(f"ASN.1 length too large: {n}")


def der_int(val: int) -> bytes:
    if val < 0:
        raise ValueError("Negative ASN.1 integer not supported")
    raw = val.to_bytes(max(1, (val.bit_length() + 8) // 8), "big")
    return b"\x02" + der_len(len(raw)) + raw


def load_private_key(path: Path):
    key_bytes = path.read_bytes()
    try:
        return serialization.load_der_private_key(key_bytes, password=None)
    except ValueError:
        return serialization.load_pem_private_key(key_bytes, password=None)


def build_header(
    kernel_size: int,
    ramdisk_size: int,
    id_digest: bytes,
    cmdline: str,
    extra_cmdline: str,
) -> bytes:
    cmdline_b = cmdline.encode("ascii")
    if len(cmdline_b) >= 512:
        raise ValueError("cmdline exceeds 511 bytes")
    extra_b = extra_cmdline.encode("ascii")
    if len(extra_b) >= 1024:
        raise ValueError("extra_cmdline exceeds 1023 bytes")

    header = bytearray(PAGE_SIZE)
    struct.pack_into(
        "<8s10I",
        header,
        0,
        b"ANDROID!",
        kernel_size,
        KERNEL_ADDR,
        ramdisk_size,
        RAMDISK_ADDR,
        0,
        SECOND_ADDR,
        TAGS_ADDR,
        PAGE_SIZE,
        0,
        OS_VERSION,
    )
    # board name at bytes 48:64 stays all-zero
    header[64:576] = (cmdline_b + b"\0").ljust(512, b"\0")
    header[576:608] = id_digest.ljust(32, b"\0")
    header[608:1632] = (extra_b + b"\0").ljust(1024, b"\0")
    return bytes(header)


def build_verified_boot_footer(
    unsigned_body: bytes, priv_key, cert_path: Path, target: str
) -> bytes:
    cert = x509.load_pem_x509_certificate(cert_path.read_bytes())
    cert_der = cert.public_bytes(serialization.Encoding.DER)

    format_ver = b"\x02\x01\x01"
    # AlgorithmIdentifier: sha256WithRSAEncryption (1.2.840.113549.1.1.11, no NULL parameter)
    alg_id = bytes.fromhex("300b06092a864886f70d01010b")

    target_b = target.encode("ascii")
    attrs_inner = (
        b"\x13" + der_len(len(target_b)) + target_b + der_int(len(unsigned_body))
    )
    attrs = b"\x30" + der_len(len(attrs_inner)) + attrs_inner

    sig = priv_key.sign(unsigned_body + attrs, padding.PKCS1v15(), hashes.SHA256())
    if len(sig) != 256:
        raise ValueError(f"Expected 256-byte RSA signature, got {len(sig)}")

    # Verify before writing
    cert.public_key().verify(
        sig, unsigned_body + attrs, padding.PKCS1v15(), hashes.SHA256()
    )

    sig_octet = b"\x04" + der_len(len(sig)) + sig
    seq_body = format_ver + cert_der + alg_id + attrs + sig_octet
    return b"\x30" + der_len(len(seq_body)) + seq_body


def main() -> int:
    parser = argparse.ArgumentParser(
        description="Pack and sign an SP8096 Android v0 boot image with VerifiedBoot v1."
    )
    parser.add_argument("--kernel", required=True, type=Path, help="Path to Image.gz")
    parser.add_argument("--dtb", required=True, type=Path, help="Path to board DTB")
    parser.add_argument(
        "--ramdisk", required=True, type=Path, help="Path to initramfs.gz"
    )
    parser.add_argument(
        "--key", required=True, type=Path, help="Path to RSA-2048 key (verity.pk8 or PEM)"
    )
    parser.add_argument(
        "--cert", required=True, type=Path, help="Path to X.509 PEM cert (verity.x509.pem)"
    )
    parser.add_argument("--out", required=True, type=Path, help="Output signed boot.img")
    parser.add_argument(
        "--target", default="/boot", help="VerifiedBoot target string (default: /boot)"
    )
    parser.add_argument("--cmdline", default=DEFAULT_CMDLINE, help="Kernel cmdline")
    parser.add_argument(
        "--extra-cmdline", default=DEFAULT_EXTRA_CMDLINE, help="Extra kernel cmdline"
    )
    args = parser.parse_args()

    kernel = args.kernel.read_bytes() + args.dtb.read_bytes()
    ramdisk = args.ramdisk.read_bytes()

    digest = hashlib.sha1()
    for part in (kernel, ramdisk, b"", b""):
        digest.update(part)
        digest.update(struct.pack("<I", len(part)))

    header = build_header(
        len(kernel), len(ramdisk), digest.digest(), args.cmdline, args.extra_cmdline
    )
    unsigned_body = (
        header
        + kernel.ljust(align(len(kernel)), b"\0")
        + ramdisk.ljust(align(len(ramdisk)), b"\0")
    )

    priv_key = load_private_key(args.key)
    footer = build_verified_boot_footer(
        unsigned_body, priv_key, args.cert, args.target
    )
    signed = unsigned_body + footer

    args.out.parent.mkdir(parents=True, exist_ok=True)
    args.out.write_bytes(signed)
    print(f"[OK] Packed & verified {args.out} ({len(signed)} bytes, target={args.target})")
    return 0


if __name__ == "__main__":
    sys.exit(main())
