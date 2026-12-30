//! Copyright © 2026 Jaisal E. K.
//!
//! This program is free software: you can redistribute it and/or modify it
//! under the terms of the GNU Affero General Public License as published
//! by the Free Software Foundation, either version 3 of the License, or
//! (at your option) any later version.
//!
//! This program is distributed in the hope that it will be useful,
//! but WITHOUT ANY WARRANTY; without even the implied warranty of
//! MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the
//! GNU Affero General Public License for more details.
//!
//! You should have received a copy of the GNU Affero General Public License
//! along with this program. If not, see <https://www.gnu.org/licenses/>.
//!
//! Portions derived from fx (https://github.com/vercel-labs/fx) are under
//! the Apache License, Version 2.0.
//! Copyright © 2025 Vercel, Inc. and fx contributors
//! Modified in 2026 by Jaisal E. K. for Rooie

const std = @import("std");

const Certificate = std.crypto.Certificate;
const Element = Certificate.der.Element;

const test_ca_base64 =
    \\MIIBmjCCAUGgAwIBAgIUKkG0GxvngvVvda2TSJMJ6MYpsvswCgYIKoZIzj0EAwIw
    \\GjEYMBYGA1UEAwwPZnggdW5pdCB0ZXN0IENBMCAXDTI2MTEyODIzMjExM1oYDzIx
    \\MjYxMTA0MjMyMTEzWjAaMRgwFgYDVQQDDA9meCB1bml0IHRlc3QgQ0EwWTATBgcq
    \\hkjOPQIBBggqhkjOPQMBBwNCAARZZx/cXDSxUILs/br6W1Wvrx3IbCtNb8qy3eIC
    \\Hv7L2Jgav2dX+C6Vt70L9KWFLvFeJN1UezUExktV6OFb7cruo2MwYTAdBgNVHQ4E
    \\FgQUrGm2MnbtPqb1Jys6bhAKWW0j8t4wHwYDVR0jBBgwFoAUrGm2MnbtPqb1Jys6
    \\bhAKWW0j8t4wDwYDVR0TAQH/BAUwAwEB/zAOBgNVHQ8BAf8EBAMCAQYwCgYIKoZI
    \\zj0EAwIDRwAwRAIgaK9x8JN+LF+/b1zV30Xn5mS7wjd639ezPWhUETbtfp4CIANt
    \\Mb0GhjYJ6qWS5jSZaIUmEkcM2w3ktNZiv6IReQa0
;

const test_rsa_ca_base64 =
    \\MIIDHzCCAgegAwIBAgIUN10SDc5x6hxm7sdXM+aV09O+foYwDQYJKoZIhvcNAQEL
    \\BQAwHjEcMBoGA1UEAwwTZnggdW5pdCB0ZXN0IFJTQSBDQTAgFw0yNjExMzAyMTQw
    \\NDVaGA8yMTI2MTEwNjIxNDA0NVowHjEcMBoGA1UEAwwTZnggdW5pdCB0ZXN0IFJT
    \\QSBDQTCCASIwDQYJKoZIhvcNAQEBBQADggEPADCCAQoCggEBAKojvzT78j19/YKZ
    \\Xqw5Hm8brktesyBmhvzDNFG6tLUEaFZH/B8Gry69wGfg+QhQe8XrufC5hSPQ38c/
    \\cT+O+uo/81wSimIofDDkHT0fwVojcgDGFjtg6O53HlUjkMJfabesVweTnUJRDiVG
    \\zHWWXSd6JBh6++CLYjVWRifl/m0wsdE8LTGXTsZiGRUmyLDkO9D4t8cSw50J0Ayc
    \\1qpkooofkpJMfHMvmCVlSQQ0HOFjLuUE2dODgFIH2jZnX0p6hDrbDi/Re9D2QfGD
    \\quulRMMJk4JeOgtDdwfLnzxu8k56jugt4w3a5xxluk+v+i/44/gfSerPa2dg5S6q
    \\IjOvwj8CAwEAAaNTMFEwHQYDVR0OBBYEFMJZ5Vh/EuSCUj3CM0mIqvwr9EK0MB8G
    \\A1UdIwQYMBaAFMJZ5Vh/EuSCUj3CM0mIqvwr9EK0MA8GA1UdEwEB/wQFMAMBAf8w
    \\DQYJKoZIhvcNAQELBQADggEBACs8g+NkgmMWz+18nig/Ko70xhCyUEefQ1jB9YtH
    \\kR93clPcw0sntmImrJXbO9bjeI6LQDjQLGqaE29ulQ4qxln5iKuG4iBRXQ81/Pwb
    \\+CRqoAV5dr3dEjTyYuQxTLxgMSE9du2ulJWWCdTgRMIwlpmxlbMnCrfjo/8vFsB3
    \\zrX6UB3Slp9FXmNG5FERv14N1yRu7nTgZ2XYOVivsuuNug/42YQyUdWpyURSakGd
    \\ijwcNL+WuMs1AWjTqS+Z2PNddhri4Z36EOgJSrgBFSVDe/zSm9NhxoOeR2u+rTVm
    \\0hJ8zrIp/L9ZlsyXH0RI7DxkMnRS7itwP3oMJBqB9uFA8kM=
;

const rsa1024_cert_base64 =
    \\MIICCzCCAXSgAwIBAgIUKAy8akKbzZvb9IpAzuUUwliRsOswDQYJKoZIhvcNAQEL
    \\BQAwHzEdMBsGA1UEAwwUZnggcnNhMTAyNCB1bml0IHRlc3QwIBcNMjYxMjI4MjEx
    \\NDQxWhgPMjEyNjEyMDQyMTE0NDFaMB8xHTAbBgNVBAMMFGZ4IHJzYTEwMjQgdW5p
    \\dCB0ZXN0MIGfMA0GCSqGSIb3DQEBAQUAA4GNADCBiQKBgQDQgoqfy34rP50+/i6i
    \\bZxbVZpavzD5L2k7lhSo0adB9LkS24q+aJ73F43jCm5SebL0V/YHuMQAjSqWWdZ9
    \\/qEhO8g2pOwJlQSzk2oG2AosQCcuYWViXhEca4b04k7w4ee1Zn5YZoadOzrXERds
    \\UR1U8Cf6JOP0tnfMoc1QfiOVmQIDAQABo0IwQDAdBgNVHQ4EFgQUNHgT1UkMJxjJ
    \\9rPwuxeOxMhmodMwDwYDVR0TAQH/BAUwAwEB/zAOBgNVHQ8BAf8EBAMCAoQwDQYJ
    \\KoZIhvcNAQELBQADgYEAmlN0UsgZOEAl6zyCtNAXoH+DamLYYcgUddKYEDv8TwN1
    \\qsvtRActt7KqcUklVdHX93U1XGmLT39qNXjuVtDk1XCd7WL2XZT6lvgzfY8JUTax
    \\Lm6hvyIHO4DQKOrRnM7wJbtQ0v/ZYC/vAWaYc1bjt01Y1ghOeG2dHfArzfVxcx4=
;

fn decodeBase64(gpa: std.mem.Allocator, text: []const u8) ![]u8 {
    const decoder = std.base64.standard.decoderWithIgnore(" \t\r\n");
    const buffer = try gpa.alloc(u8, decoder.calcSizeUpperBound(text.len));
    defer gpa.free(buffer);
    const len = try decoder.decode(buffer, text);
    return gpa.dupe(u8, buffer[0..len]);
}

fn testCaDer(gpa: std.mem.Allocator) ![]u8 {
    return decodeBase64(gpa, test_ca_base64);
}

fn testRsaCaDer(gpa: std.mem.Allocator) ![]u8 {
    return decodeBase64(gpa, test_rsa_ca_base64);
}

fn appendTestTlv(out: *std.ArrayList(u8), alloc: std.mem.Allocator, tag: u8, body: []const u8) !void {
    try out.append(alloc, tag);
    if (body.len < 0x80) {
        try out.append(alloc, @intCast(body.len));
    } else if (body.len <= 0xff) {
        try out.appendSlice(alloc, &.{ 0x81, @intCast(body.len) });
    } else {
        try out.appendSlice(alloc, &.{ 0x82, @intCast((body.len >> 8) & 0xff), @intCast(body.len & 0xff) });
    }
    try out.appendSlice(alloc, body);
}

fn wrapTestTlv(alloc: std.mem.Allocator, tag: u8, body: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(alloc);
    try appendTestTlv(&out, alloc, tag, body);
    return out.toOwnedSlice(alloc);
}

fn appendTls12Record(out: *std.ArrayList(u8), alloc: std.mem.Allocator, hs_type: u8, body: []const u8) !void {
    const hs_len = 4 + body.len;
    try out.appendSlice(alloc, &.{
        0x16,
        0x03,
        0x03,
        @intCast((hs_len >> 8) & 0xff),
        @intCast(hs_len & 0xff),
        hs_type,
        @intCast((body.len >> 16) & 0xff),
        @intCast((body.len >> 8) & 0xff),
        @intCast(body.len & 0xff),
    });
    try out.appendSlice(alloc, body);
}

fn buildMinimalTestCert(alloc: std.mem.Allocator, pub_key_oid: []const u8, pub_key_tlv: []const u8, san_value: ?[]const u8, extra_extension: ?[]const u8) ![]u8 {
    var alg_body: std.ArrayList(u8) = .empty;
    defer alg_body.deinit(alloc);
    try appendTestTlv(&alg_body, alloc, 0x06, "\x2a\x86\x48\x86\xf7\x0d\x01\x01\x0b");
    const alg = try wrapTestTlv(alloc, 0x30, alg_body.items);
    defer alloc.free(alg);

    var spki_alg_body: std.ArrayList(u8) = .empty;
    defer spki_alg_body.deinit(alloc);
    try appendTestTlv(&spki_alg_body, alloc, 0x06, pub_key_oid);
    var spki_body: std.ArrayList(u8) = .empty;
    defer spki_body.deinit(alloc);
    try appendTestTlv(&spki_body, alloc, 0x30, spki_alg_body.items);
    try spki_body.appendSlice(alloc, pub_key_tlv);
    const spki = try wrapTestTlv(alloc, 0x30, spki_body.items);
    defer alloc.free(spki);

    var validity_body: std.ArrayList(u8) = .empty;
    defer validity_body.deinit(alloc);
    try appendTestTlv(&validity_body, alloc, 0x17, "260101000000Z");
    try appendTestTlv(&validity_body, alloc, 0x17, "360101000000Z");
    const validity = try wrapTestTlv(alloc, 0x30, validity_body.items);
    defer alloc.free(validity);

    var tbs_body: std.ArrayList(u8) = .empty;
    defer tbs_body.deinit(alloc);
    try appendTestTlv(&tbs_body, alloc, 0xa0, "\x02\x01\x02");
    try appendTestTlv(&tbs_body, alloc, 0x02, "\x01");
    try tbs_body.appendSlice(alloc, alg);
    try appendTestTlv(&tbs_body, alloc, 0x30, "");
    try tbs_body.appendSlice(alloc, validity);
    try appendTestTlv(&tbs_body, alloc, 0x30, "");
    try tbs_body.appendSlice(alloc, spki);
    var ext_list: std.ArrayList(u8) = .empty;
    defer ext_list.deinit(alloc);
    if (san_value) |san| {
        var ext_body: std.ArrayList(u8) = .empty;
        defer ext_body.deinit(alloc);
        try appendTestTlv(&ext_body, alloc, 0x06, "\x55\x1d\x11");
        try appendTestTlv(&ext_body, alloc, 0x04, san);
        const ext = try wrapTestTlv(alloc, 0x30, ext_body.items);
        defer alloc.free(ext);
        try ext_list.appendSlice(alloc, ext);
    }
    if (extra_extension) |extra| try ext_list.appendSlice(alloc, extra);
    if (ext_list.items.len > 0) {
        const seq = try wrapTestTlv(alloc, 0x30, ext_list.items);
        defer alloc.free(seq);
        try appendTestTlv(&tbs_body, alloc, 0xa3, seq);
    }

    var cert_body: std.ArrayList(u8) = .empty;
    defer cert_body.deinit(alloc);
    try appendTestTlv(&cert_body, alloc, 0x30, tbs_body.items);
    try cert_body.appendSlice(alloc, alg);
    try cert_body.appendSlice(alloc, "\x03\x02\x00\x01");
    return wrapTestTlv(alloc, 0x30, cert_body.items);
}

const HostOption = @TypeOf(@as(std.crypto.tls.Client.Options, undefined).host);

fn runInMemoryTls12(
    alloc: std.mem.Allocator,
    server_records: []const u8,
    bundle: *Certificate.Bundle,
    host: HostOption,
    now_sec: i64,
) anyerror!void {
    const min_len = std.crypto.tls.Client.min_buffer_len;
    const in_buf = try alloc.alloc(u8, min_len);
    defer alloc.free(in_buf);
    @memcpy(in_buf[0..server_records.len], server_records);
    var reader: std.Io.Reader = .fixed(in_buf);
    reader.end = server_records.len;

    const out_buf = try alloc.alloc(u8, min_len);
    defer alloc.free(out_buf);
    var writer: std.Io.Writer = .fixed(out_buf);

    const tls_read = try alloc.alloc(u8, min_len);
    defer alloc.free(tls_read);
    const tls_write = try alloc.alloc(u8, min_len);
    defer alloc.free(tls_write);

    var entropy: [std.crypto.tls.Client.Options.entropy_len]u8 = @splat(0x42);
    var lock: std.Io.RwLock = .init;
    _ = try std.crypto.tls.Client.init(&reader, &writer, .{
        .host = host,
        .ca = .{ .bundle = .{ .gpa = alloc, .io = std.testing.io, .lock = &lock, .bundle = bundle } },
        .read_buffer = tls_read,
        .write_buffer = tls_write,
        .entropy = &entropy,
        .realtime_now = .{ .nanoseconds = @as(i96, now_sec) * std.time.ns_per_s },
    });
}

fn makeOddModulus(buf: []u8, bit_len: usize) []u8 {
    const n = (bit_len + 7) / 8;
    const top: u8 = @as(u8, 1) << @intCast((bit_len - 1) % 8);
    buf[0] = (buf[0] & (top - 1)) | top;
    buf[n - 1] |= 1;
    return buf[0..n];
}

fn expectModulusFloor(modulus: []const u8, bits: usize) !void {
    const e = [_]u8{ 1, 0, 1 };
    if (bits < 2048) {
        try std.testing.expectError(error.CertificatePublicKeyInvalid, Certificate.rsa.PublicKey.fromBytes(&e, modulus));
    } else {
        _ = try Certificate.rsa.PublicKey.fromBytes(&e, modulus);
    }
}

test "cert_der_check: DER parser, bit string, SAN, RSA key, and Bundle reject out-of-range inputs" {
    const alloc = std.testing.allocator;
    const bad_elements = [_][]const u8{
        "",
        "\x30",
        "\x30\x05\x01",
        "\x30\x80",
        "\x30\x81",
        "\x30\x82\x01\x00",
        "\x30\x84\xff\xff\xff\xff",
        "\x30\x85\x00\x00\x00\x00\x01",
    };
    for (bad_elements) |input| {
        try std.testing.expectError(error.CertificateFieldHasInvalidLength, Element.parse(input, 0));
    }
    try std.testing.expectError(error.CertificateFieldHasInvalidLength, Element.parse("\x30\x00", std.math.maxInt(u32)));
    try std.testing.expectError(error.CertificateFieldHasInvalidLength, Element.parse("\x30\x00", 2));

    const empty_bs: Certificate = .{ .buffer = "\x03\x00", .index = 0 };
    const bs_elem = try Element.parse(empty_bs.buffer, 0);
    try std.testing.expectError(error.CertificateHasInvalidBitString, Certificate.parseBitString(empty_bs, bs_elem));
    try std.testing.expectError(error.CertificateHasInvalidBitString, Certificate.parseBitString(empty_bs, .{
        .identifier = bs_elem.identifier,
        .slice = .{ .start = 1, .end = 99 },
    }));

    for ([_][]const u8{ test_ca_base64, test_rsa_ca_base64 }) |b64| {
        const der = try decodeBase64(alloc, b64);
        defer alloc.free(der);
        for (0..der.len) |prefix_len| {
            if (Certificate.parse(.{ .buffer = der[0..prefix_len], .index = 0 })) |_| {
                return error.TestUnexpectedResult;
            } else |_| {}
        }
    }

    for ([_][]const u8{ "", "\x30", "\x30\x03\x02\x05", "\x30\x04\x02\x01\x01\x02" }) |key| {
        try std.testing.expectError(error.CertificateFieldHasInvalidLength, Certificate.rsa.PublicKey.parseDer(key));
    }

    const rsa_oid = "\x2a\x86\x48\x86\xf7\x0d\x01\x01\x01";
    const san_cert = try buildMinimalTestCert(alloc, rsa_oid, "\x03\x02\x00\x01", "\x30\x82\x00\x20", null);
    defer alloc.free(san_cert);
    const parsed_san = try Certificate.parse(.{ .buffer = san_cert, .index = 0 });
    try std.testing.expectError(error.CertificateFieldHasInvalidLength, parsed_san.verifyHostName("example.test"));

    var bundle: Certificate.Bundle = .empty;
    defer bundle.deinit(alloc);
    try bundle.bytes.appendSlice(alloc, "\x30\x82\x01\x00");
    try std.testing.expectError(error.CertificateFieldHasInvalidLength, bundle.parseCert(alloc, 0, 1798300000));
}

test "cert_der_check: TLS 1.2 rejects malformed peer DER and mismatched RSA signature lengths" {
    const alloc = std.testing.allocator;
    const rsa_ca = try testRsaCaDer(alloc);
    defer alloc.free(rsa_ca);
    const parsed_ca = try Certificate.parse(.{ .buffer = rsa_ca, .index = 0 });
    const now_sec: i64 = @intCast(parsed_ca.validity.not_before);

    var bundle: Certificate.Bundle = .empty;
    defer bundle.deinit(alloc);
    try bundle.bytes.appendSlice(alloc, rsa_ca);
    try bundle.parseCert(alloc, 0, now_sec);

    const pss_oid = "\x2a\x86\x48\x86\xf7\x0d\x01\x01\x0a";
    const bad_pss_cert = try buildMinimalTestCert(alloc, pss_oid, "\x03\x05\x00\x30\x82\x00\x20", null, null);
    defer alloc.free(bad_pss_cert);

    const rsa_oid = "\x2a\x86\x48\x86\xf7\x0d\x01\x01\x01";
    const bad_san_cert = try buildMinimalTestCert(alloc, rsa_oid, "\x03\x02\x00\x01", "\x30\x82\x00\x20", null);
    defer alloc.free(bad_san_cert);

    const server_hello = [_]u8{ 0x03, 0x03 } ++ @as([32]u8, @splat(0x11)) ++ [_]u8{ 0x00, 0xc0, 0x2f, 0x00 };

    const appendCert = struct {
        fn call(out: *std.ArrayList(u8), a: std.mem.Allocator, der: []const u8) !void {
            var body: std.ArrayList(u8) = .empty;
            defer body.deinit(a);
            const total = 3 + der.len;
            try body.appendSlice(a, &.{
                @intCast((total >> 16) & 0xff),
                @intCast((total >> 8) & 0xff),
                @intCast(total & 0xff),
                @intCast((der.len >> 16) & 0xff),
                @intCast((der.len >> 8) & 0xff),
                @intCast(der.len & 0xff),
            });
            try body.appendSlice(a, der);
            try appendTls12Record(out, a, 0x0b, body.items);
        }
    }.call;

    const appendSke = struct {
        fn call(out: *std.ArrayList(u8), a: std.mem.Allocator, scheme: [2]u8, sig_len: usize) !void {
            var body: std.ArrayList(u8) = .empty;
            defer body.deinit(a);
            try body.appendSlice(a, &.{ 0x03, 0x00, 0x1d, 32 });
            try body.appendNTimes(a, 0x22, 32);
            try body.appendSlice(a, &scheme);
            try body.appendSlice(a, &.{ @intCast((sig_len >> 8) & 0xff), @intCast(sig_len & 0xff) });
            try body.appendNTimes(a, 0x41, sig_len);
            try appendTls12Record(out, a, 0x0c, body.items);
        }
    }.call;

    for ([_][]const u8{ "", "\x30\x82\x01\x00" }) |der| {
        var wire: std.ArrayList(u8) = .empty;
        defer wire.deinit(alloc);
        try appendTls12Record(&wire, alloc, 0x02, &server_hello);
        try appendCert(&wire, alloc, der);
        try std.testing.expectError(error.CertificateFieldHasInvalidLength, runInMemoryTls12(alloc, wire.items, &bundle, .no_verification, now_sec));
    }

    {
        var wire: std.ArrayList(u8) = .empty;
        defer wire.deinit(alloc);
        try appendTls12Record(&wire, alloc, 0x02, &server_hello);
        try appendCert(&wire, alloc, bad_san_cert);
        try std.testing.expectError(error.CertificateFieldHasInvalidLength, runInMemoryTls12(alloc, wire.items, &bundle, .{ .explicit = "example.test" }, now_sec));
    }

    {
        var wire: std.ArrayList(u8) = .empty;
        defer wire.deinit(alloc);
        try appendTls12Record(&wire, alloc, 0x02, &server_hello);
        try appendCert(&wire, alloc, bad_pss_cert);
        try appendSke(&wire, alloc, .{ 0x08, 0x09 }, 256);
        const min_len = std.crypto.tls.Client.min_buffer_len;
        const in_buf = try alloc.alloc(u8, min_len);
        defer alloc.free(in_buf);
        @memcpy(in_buf[0..wire.items.len], wire.items);
        var reader: std.Io.Reader = .fixed(in_buf);
        reader.end = wire.items.len;
        const out_buf = try alloc.alloc(u8, min_len);
        defer alloc.free(out_buf);
        var writer: std.Io.Writer = .fixed(out_buf);
        const tls_read = try alloc.alloc(u8, min_len);
        defer alloc.free(tls_read);
        const tls_write = try alloc.alloc(u8, min_len);
        defer alloc.free(tls_write);
        var entropy: [std.crypto.tls.Client.Options.entropy_len]u8 = @splat(0x42);
        try std.testing.expectError(error.CertificateFieldHasInvalidLength, std.crypto.tls.Client.init(&reader, &writer, .{
            .host = .no_verification,
            .ca = .no_verification,
            .read_buffer = tls_read,
            .write_buffer = tls_write,
            .entropy = &entropy,
            .realtime_now = .{ .nanoseconds = @as(i96, now_sec) * std.time.ns_per_s },
        }));
    }

    for ([_]usize{ 0, 100, 255, 257, 500, 4096 }) |sig_len| {
        var wire: std.ArrayList(u8) = .empty;
        defer wire.deinit(alloc);
        try appendTls12Record(&wire, alloc, 0x02, &server_hello);
        try appendCert(&wire, alloc, rsa_ca);
        try appendSke(&wire, alloc, .{ 0x04, 0x01 }, sig_len);
        try appendTls12Record(&wire, alloc, 0x0e, "");
        try std.testing.expectError(error.InvalidEncoding, runInMemoryTls12(alloc, wire.items, &bundle, .no_verification, now_sec));
    }
}

test "cert_der_check: TLS handshake reports leaf keyUsage without digitalSignature" {
    const alloc = std.testing.allocator;
    const ku_ext = blk: {
        var ext_body: std.ArrayList(u8) = .empty;
        defer ext_body.deinit(alloc);
        try appendTestTlv(&ext_body, alloc, 0x06, "\x55\x1d\x0f");
        try appendTestTlv(&ext_body, alloc, 0x01, "\xff");
        try appendTestTlv(&ext_body, alloc, 0x04, "\x03\x02\x05\x20");
        break :blk try wrapTestTlv(alloc, 0x30, ext_body.items);
    };
    defer alloc.free(ku_ext);
    const rsa_oid = "\x2a\x86\x48\x86\xf7\x0d\x01\x01\x01";
    const cert = try buildMinimalTestCert(alloc, rsa_oid, "\x03\x02\x00\x01", null, ku_ext);
    defer alloc.free(cert);
    const server_hello = [_]u8{ 0x03, 0x03 } ++ @as([32]u8, @splat(0x11)) ++ [_]u8{ 0x00, 0xc0, 0x2f, 0x00 };
    var body: std.ArrayList(u8) = .empty;
    defer body.deinit(alloc);
    const total = 3 + cert.len;
    try body.appendSlice(alloc, &.{
        @intCast((total >> 16) & 0xff),
        @intCast((total >> 8) & 0xff),
        @intCast(total & 0xff),
        @intCast((cert.len >> 16) & 0xff),
        @intCast((cert.len >> 8) & 0xff),
        @intCast(cert.len & 0xff),
    });
    try body.appendSlice(alloc, cert);
    var wire: std.ArrayList(u8) = .empty;
    defer wire.deinit(alloc);
    try appendTls12Record(&wire, alloc, 0x02, &server_hello);
    try appendTls12Record(&wire, alloc, 0x0b, body.items);
    const min_len = std.crypto.tls.Client.min_buffer_len;
    const in_buf = try alloc.alloc(u8, min_len);
    defer alloc.free(in_buf);
    @memcpy(in_buf[0..wire.items.len], wire.items);
    var reader: std.Io.Reader = .fixed(in_buf);
    reader.end = wire.items.len;
    const out_buf = try alloc.alloc(u8, min_len);
    defer alloc.free(out_buf);
    var writer: std.Io.Writer = .fixed(out_buf);
    const tls_read = try alloc.alloc(u8, min_len);
    defer alloc.free(tls_read);
    const tls_write = try alloc.alloc(u8, min_len);
    defer alloc.free(tls_write);
    var entropy: [std.crypto.tls.Client.Options.entropy_len]u8 = @splat(0x42);
    var bundle: Certificate.Bundle = .empty;
    defer bundle.deinit(alloc);
    var lock: std.Io.RwLock = .init;
    try std.testing.expectError(error.TlsCertificateKeyUsageNotAllowed, std.crypto.tls.Client.init(&reader, &writer, .{
        .host = .no_verification,
        .ca = .{ .bundle = .{ .gpa = alloc, .io = std.testing.io, .lock = &lock, .bundle = &bundle } },
        .read_buffer = tls_read,
        .write_buffer = tls_write,
        .entropy = &entropy,
        .realtime_now = .{ .nanoseconds = 0 },
    }));
}

test "cert_der_check: minimum RSA modulus is 2048 bits" {
    const alloc = std.testing.allocator;
    var buf: [512]u8 = undefined;
    for ([_]usize{ 512, 1024, 1536, 2040, 2041, 2047, 2048, 3072, 4096 }) |bits| {
        @memset(&buf, 0);
        try expectModulusFloor(makeOddModulus(&buf, bits), bits);
    }

    var key_der: std.ArrayList(u8) = .empty;
    defer key_der.deinit(alloc);
    try key_der.append(alloc, 0x02);
    try key_der.append(alloc, 0x82);
    try key_der.append(alloc, 0x01);
    try key_der.append(alloc, 0x01);
    try key_der.append(alloc, 0x00);
    @memset(buf[0..256], 0x55);
    buf[0] = 0x80;
    buf[255] = 0x01;
    try key_der.appendSlice(alloc, buf[0..256]);
    try appendTestTlv(&key_der, alloc, 0x02, "\x01\x00\x01");
    const padded_der = try wrapTestTlv(alloc, 0x30, key_der.items);
    defer alloc.free(padded_der);
    const components = try Certificate.rsa.PublicKey.parseDer(padded_der);
    try std.testing.expectEqual(@as(usize, 256), components.modulus.len);
    _ = try Certificate.rsa.PublicKey.fromBytes(components.exponent, components.modulus);

    const rsa1024 = try decodeBase64(alloc, rsa1024_cert_base64);
    defer alloc.free(rsa1024);
    const parsed = try Certificate.parse(.{ .buffer = rsa1024, .index = 0 });
    const now_sec: i64 = @intCast(parsed.validity.not_before);
    var bundle: Certificate.Bundle = .empty;
    defer bundle.deinit(alloc);
    try bundle.bytes.appendSlice(alloc, rsa1024);
    try bundle.parseCert(alloc, 0, now_sec);
    try std.testing.expectError(error.CertificateSignatureUnsupportedBitCount, parsed.verify(parsed, now_sec));
}

const PssTest = struct {
    const Pss = Certificate.rsa.PSSSignature;
    const Mod = std.crypto.ff.Modulus(2048);

    const n_hex =
        "ada4a89910636ea8b231236e901608ca98e96fb23d1aed0340d91fe90346f1da" ++
        "18b431a88bf2ca6a87d8916e1ef7d720d972e9775be9d3462206c3442ca214be" ++
        "c5b7df976b308e74a2c2f3d64e762b5bb57d9942448de3ee2431c6723b9fcd91" ++
        "00284043f1b9d3ccbcebcf2c68c97d2ab12318ea21854d42ecc6d00e1593da59" ++
        "74ba5197f476c492f75adf91d2493f2df361b4caac1707141d39821a519140a3" ++
        "21a4d271cfc4a7e491d0d02b748a0be8d8b5b21c965dcc4ff94a69e5aed86c1b" ++
        "791d59fda297871a98cfbf365e6592eb7d726ed6b6c654e2d063c32bf852576f" ++
        "ef66e7b2fb88d90801260808594a8201c51353ec952356eca62ec718261173dd";
    const d_hex =
        "5381cbf92c89fd1650f7d3b7e0c050030acdbcc345a2b4d82b30202a01c2f51d" ++
        "b362b93cfaecccceb5bcff97ab79fa7218512c9913d15c232ecafcce44febfa6" ++
        "4d54d3c930a9fde076c3f5db1b09b66958db69c096527c8ab2ca634add84c92a" ++
        "121ec96543936019e6c32af38b035758182f2e54aec13a3a54bf7a2043dd4294" ++
        "96d49e9b950db92e721823dc022f2a0dade24e67ed0dc225709dc29c39e1c7f7" ++
        "9c9f6dcc2af94fd3477c6d4a85f29eb563d1ff3ea2f995de44d230b2af925a2e" ++
        "b0651dd8d4f63008905f512bdececc39a555870e319b12747da7c710efc26ee5" ++
        "f3220f84bf08c44fd2b52555b8f4189fc154f2a9d211d14c82771aeda03c4deb";

    fn hex256(hex: []const u8) [256]u8 {
        var out: [256]u8 = undefined;
        _ = std.fmt.hexToBytes(&out, hex) catch unreachable;
        return out;
    }

    fn encode(comptime H: type, msg: []const u8, salt: [H.digest_length]u8) [256]u8 {
        const hl = H.digest_length;
        const dl = 256 - hl - 1;
        var mp: [8 + hl * 2]u8 = @splat(0);
        H.hash(msg, mp[8..][0..hl], .{});
        @memcpy(mp[8 + hl ..], &salt);
        var em: [256]u8 = undefined;
        H.hash(&mp, em[dl..][0..hl], .{});
        var mb: [hl + 4]u8 = undefined;
        @memcpy(mb[0..hl], em[dl..][0..hl]);
        var dig: [hl]u8 = undefined;
        var ctr: u32 = 0;
        var i: usize = 0;
        while (i < dl) : (ctr += 1) {
            std.mem.writeInt(u32, mb[hl..][0..4], ctr, .big);
            H.hash(&mb, &dig, .{});
            const take = @min(hl, dl - i);
            @memcpy(em[i..][0..take], dig[0..take]);
            i += take;
        }
        em[dl - hl - 1] ^= 0x01;
        for (0..hl) |j| em[dl - hl + j] ^= salt[j];
        em[0] &= 0x7f;
        em[255] = 0xbc;
        return em;
    }

    fn sign(mod: Mod, d: []const u8, em: [256]u8) ![256]u8 {
        var sig: [256]u8 = undefined;
        try (try mod.powWithEncodedPublicExponent(try Mod.Fe.fromBytes(mod, &em, .big), d, .big)).toBytes(&sig, .big);
        return sig;
    }
};

test "cert_der_check: RSA-PSS verifies valid encoding and rejects non-zero padding octets" {
    const n = PssTest.hex256(PssTest.n_hex);
    const d = PssTest.hex256(PssTest.d_hex);
    const mod = try PssTest.Mod.fromBytes(&n, .big);
    const key = try Certificate.rsa.PublicKey.fromBytes(&.{ 1, 0, 1 }, &n);
    const Sha256 = std.crypto.hash.sha2.Sha256;
    const msg = "rooie-pss-padding-check";
    const base_em = PssTest.encode(Sha256, msg, @splat(0x5a));
    const base_sig = try PssTest.sign(mod, &d, base_em);
    try PssTest.Pss.verify(256, base_sig, msg, key, Sha256);

    for ([_]usize{ 0, 1, 10, 95, 188, 189 }) |pos| {
        var em = base_em;
        em[pos] ^= 0x01;
        const sig = try PssTest.sign(mod, &d, em);
        try std.testing.expectError(error.InvalidSignature, PssTest.Pss.verify(256, sig, msg, key, Sha256));
    }
    {
        var em = base_em;
        em[190] ^= 0x01;
        const sig = try PssTest.sign(mod, &d, em);
        try std.testing.expectError(error.InvalidSignature, PssTest.Pss.verify(256, sig, msg, key, Sha256));
    }
    {
        var em = base_em;
        em[255] ^= 0x01;
        const sig = try PssTest.sign(mod, &d, em);
        try std.testing.expectError(error.InvalidSignature, PssTest.Pss.verify(256, sig, msg, key, Sha256));
    }
    try std.testing.expectError(error.InvalidSignature, PssTest.Pss.verify(256, base_sig, "other-msg", key, Sha256));

    inline for (.{ .{ std.crypto.hash.sha2.Sha384, 158 }, .{ std.crypto.hash.sha2.Sha512, 126 } }) |spec| {
        const H = spec[0];
        const ps_len = spec[1];
        const em0 = PssTest.encode(H, msg, @splat(0x33));
        const sig0 = try PssTest.sign(mod, &d, em0);
        try PssTest.Pss.verify(256, sig0, msg, key, H);
        for ([_]usize{ 0, ps_len - 2, ps_len - 1 }) |pos| {
            var em = em0;
            em[pos] ^= 0x01;
            const sig = try PssTest.sign(mod, &d, em);
            try std.testing.expectError(error.InvalidSignature, PssTest.Pss.verify(256, sig, msg, key, H));
        }
    }
}

fn checkPssModBitsCase(comptime len: usize, mod: [len]u8, sig: [len]u8, allow_invalid_key: bool) !void {
    const rsa = Certificate.rsa;
    const key = rsa.PublicKey.fromBytes(&.{ 0x01, 0x00, 0x01 }, &mod) catch |err| {
        if (allow_invalid_key and err == error.CertificatePublicKeyInvalid) return;
        return err;
    };
    inline for (.{ std.crypto.hash.sha2.Sha256, std.crypto.hash.sha2.Sha384, std.crypto.hash.sha2.Sha512 }) |Hash| {
        try std.testing.expectError(
            error.InvalidSignature,
            rsa.PSSSignature.concatVerify(len, sig, &.{"tls-pss"}, key, Hash),
        );
    }
}

test "cert_der_check: RSA-PSS rejects mod_bits % 8 == 1 keys without panicking" {
    inline for (.{ .{ 384, false }, .{ 512, false }, .{ 256, true } }) |entry| {
        const len = entry[0];
        var mod: [len]u8 = @splat(0);
        mod[0] = 0x01;
        mod[len - 1] = 0x01;
        var sig_one: [len]u8 = @splat(0);
        sig_one[len - 1] = 1;
        var sig_neg_one = mod;
        sig_neg_one[len - 1] -= 1;
        try checkPssModBitsCase(len, mod, sig_one, entry[1]);
        try checkPssModBitsCase(len, mod, sig_neg_one, entry[1]);
    }
    var mod_3065: [384]u8 = @splat(0x55);
    mod_3065[0] = 0x01;
    const key_3065 = try Certificate.rsa.PublicKey.fromBytes(&.{ 0x01, 0x00, 0x01 }, &mod_3065);
    const short_sig: [256]u8 = @splat(0);
    try std.testing.expectError(
        error.InvalidSignature,
        Certificate.rsa.PSSSignature.concatVerify(256, short_sig, &.{"x"}, key_3065, std.crypto.hash.sha2.Sha256),
    );
}

test "cert_der_check: fixed-seed RSA-PSS signatures across modulus widths never panic" {
    var prng = std.Random.DefaultPrng.init(0x20261229);
    const rand = prng.random();
    inline for (.{ .{ 256, true }, .{ 384, false }, .{ 512, false } }) |entry| {
        const len = entry[0];
        for ([_]u8{ 0x01, 0x02, 0x80, 0xff }) |first| {
            for (0..4) |_| {
                var mod: [len]u8 = undefined;
                var sig: [len]u8 = undefined;
                rand.bytes(&mod);
                rand.bytes(&sig);
                mod[0] = first;
                mod[len - 1] |= 1;
                sig[0] = if (first == 0x01) 0x00 else rand.uintLessThan(u8, first);
                try checkPssModBitsCase(len, mod, sig, entry[1]);
            }
        }
    }
}

fn exerciseStdDerParsers(bytes: []const u8) void {
    _ = Element.parse(bytes, 0) catch {};
    _ = Certificate.rsa.PublicKey.parseDer(bytes) catch {};
    if (Certificate.parse(.{ .buffer = bytes, .index = 0 })) |parsed| {
        _ = parsed.verifyHostName("example.test") catch {};
        _ = parsed.verifyHostName("127.0.0.1") catch {};
        if (parsed.pub_key_algo == .rsaEncryption or parsed.pub_key_algo == .rsassa_pss) {
            _ = Certificate.rsa.PublicKey.parseDer(parsed.pubKey()) catch {};
        }
    } else |_| {}
}

test "cert_der_check: fixed-seed mutations never panic std Certificate parsers" {
    const alloc = std.testing.allocator;
    const seeds = [_][]const u8{
        try testCaDer(alloc),
        try testRsaCaDer(alloc),
    };
    defer for (seeds) |s| alloc.free(s);

    var prng = std.Random.DefaultPrng.init(0x20261226);
    const rand = prng.random();
    var scratch: [1024]u8 = undefined;

    for (0..200) |_| {
        const base = seeds[rand.uintLessThan(usize, seeds.len)];
        const len = rand.uintAtMost(usize, @min(base.len, scratch.len));
        @memcpy(scratch[0..len], base[0..len]);
        const flips = rand.uintLessThan(usize, 6);
        for (0..flips) |_| {
            if (len > 0) scratch[rand.uintLessThan(usize, len)] = rand.int(u8);
        }
        exerciseStdDerParsers(scratch[0..len]);
    }
}
