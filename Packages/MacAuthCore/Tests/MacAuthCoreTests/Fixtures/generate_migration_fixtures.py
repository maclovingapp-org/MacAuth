#!/usr/bin/env python3
"""Generate sanitized otpauth-migration fixtures with Google's reference
protobuf runtime (pip install protobuf), independently of MacAuth's decoder.

Every secret is either an RFC 4226/6238 published sample key or an obviously
synthetic byte pattern. No real account data is used.

Usage: python3 generate_migration_fixtures.py > migration_fixtures.json
"""
import base64
import json
import urllib.parse

from google.protobuf import descriptor_pb2, descriptor_pool, message_factory

F = descriptor_pb2.FieldDescriptorProto


def build_schema():
    file_proto = descriptor_pb2.FileDescriptorProto(name="migration.proto", package="fixture", syntax="proto3")
    payload = file_proto.message_type.add(name="MigrationPayload")

    algorithm = payload.enum_type.add(name="Algorithm")
    for name, number in [("ALGORITHM_UNSPECIFIED", 0), ("SHA1", 1), ("SHA256", 2), ("SHA512", 3), ("MD5", 4)]:
        algorithm.value.add(name=name, number=number)
    digits = payload.enum_type.add(name="DigitCount")
    for name, number in [("DIGIT_COUNT_UNSPECIFIED", 0), ("SIX", 1), ("EIGHT", 2)]:
        digits.value.add(name=name, number=number)
    otp_type = payload.enum_type.add(name="OtpType")
    for name, number in [("OTP_TYPE_UNSPECIFIED", 0), ("HOTP", 1), ("TOTP", 2)]:
        otp_type.value.add(name=name, number=number)

    params = payload.nested_type.add(name="OtpParameters")
    params.field.add(name="secret", number=1, type=F.TYPE_BYTES, label=F.LABEL_OPTIONAL)
    params.field.add(name="name", number=2, type=F.TYPE_STRING, label=F.LABEL_OPTIONAL)
    params.field.add(name="issuer", number=3, type=F.TYPE_STRING, label=F.LABEL_OPTIONAL)
    params.field.add(name="algorithm", number=4, type=F.TYPE_ENUM, label=F.LABEL_OPTIONAL,
                     type_name=".fixture.MigrationPayload.Algorithm")
    params.field.add(name="digits", number=5, type=F.TYPE_ENUM, label=F.LABEL_OPTIONAL,
                     type_name=".fixture.MigrationPayload.DigitCount")
    params.field.add(name="type", number=6, type=F.TYPE_ENUM, label=F.LABEL_OPTIONAL,
                     type_name=".fixture.MigrationPayload.OtpType")
    params.field.add(name="counter", number=7, type=F.TYPE_INT64, label=F.LABEL_OPTIONAL)

    payload.field.add(name="otp_parameters", number=1, type=F.TYPE_MESSAGE, label=F.LABEL_REPEATED,
                      type_name=".fixture.MigrationPayload.OtpParameters")
    payload.field.add(name="version", number=2, type=F.TYPE_INT32, label=F.LABEL_OPTIONAL)
    payload.field.add(name="batch_size", number=3, type=F.TYPE_INT32, label=F.LABEL_OPTIONAL)
    payload.field.add(name="batch_index", number=4, type=F.TYPE_INT32, label=F.LABEL_OPTIONAL)
    payload.field.add(name="batch_id", number=5, type=F.TYPE_INT32, label=F.LABEL_OPTIONAL)

    pool = descriptor_pool.DescriptorPool()
    pool.Add(file_proto)
    return message_factory.GetMessageClass(pool.FindMessageTypeByName("fixture.MigrationPayload"))


MigrationPayload = build_schema()

RFC_SHA1 = b"12345678901234567890"
RFC_SHA256 = b"12345678901234567890123456789012"
SYNTHETIC_A = bytes(range(1, 21))
SYNTHETIC_B = bytes([0xA5] * 16)


def add(payload, secret, name, issuer, algorithm, digits, otp_type, counter=0):
    entry = payload.otp_parameters.add()
    entry.secret = secret
    entry.name = name
    entry.issuer = issuer
    entry.algorithm = algorithm
    entry.digits = digits
    entry.type = otp_type
    entry.counter = counter


def uri(raw):
    return "otpauth-migration://offline?data=" + urllib.parse.quote(base64.b64encode(raw).decode(), safe="")


fixtures = {}

single = MigrationPayload(version=1, batch_size=1, batch_index=0, batch_id=42)
add(single, RFC_SHA1, "alice@example.com", "Example", 1, 1, 2)
fixtures["single_totp"] = uri(single.SerializeToString())

multi = MigrationPayload(version=1, batch_size=1, batch_index=0, batch_id=7)
add(multi, RFC_SHA256, "carol@example.org", "Sample Bank", 2, 2, 2)
add(multi, SYNTHETIC_A, "Widgets:bob", "Widgets", 1, 1, 1, counter=5)
add(multi, RFC_SHA256, "carol@example.org", "Sample Bank", 2, 2, 2)  # duplicate
add(multi, SYNTHETIC_B, "legacy", "Old Service", 4, 1, 2)            # MD5: unsupported
add(multi, SYNTHETIC_B, "no-type", "Unknown", 1, 1, 0)                # type unspecified: unsupported
fixtures["multi_mixed"] = uri(multi.SerializeToString())

batch = MigrationPayload(version=1, batch_size=3, batch_index=1, batch_id=-12345)
add(batch, SYNTHETIC_A, "dave", "", 1, 1, 2)
fixtures["batch_2_of_3"] = uri(batch.SerializeToString())

# Current Google Authenticator exports are stamped version 2.
current = MigrationPayload(version=2, batch_size=1, batch_index=0, batch_id=1)
add(current, RFC_SHA1, "current", "Example", 1, 1, 2)
fixtures["current_version"] = uri(current.SerializeToString())

future = MigrationPayload(version=3, batch_size=1, batch_index=0, batch_id=1)
add(future, RFC_SHA1, "future", "Example", 1, 1, 2)
fixtures["future_version"] = uri(future.SerializeToString())

bad_batch = MigrationPayload(version=1, batch_size=2, batch_index=5, batch_id=1)
add(bad_batch, RFC_SHA1, "x", "Example", 1, 1, 2)
fixtures["invalid_batch"] = uri(bad_batch.SerializeToString())

empty = MigrationPayload(version=1, batch_size=1, batch_index=0, batch_id=1)
fixtures["empty"] = uri(empty.SerializeToString())

# Unknown field 99 (varint) appended: must be skipped.
unknown = single.SerializeToString() + bytes([0x98, 0x06, 0x01])
fixtures["unknown_field"] = uri(unknown)

fixtures["truncated"] = uri(single.SerializeToString()[:-5])

print(json.dumps(fixtures, indent=2, sort_keys=True))
