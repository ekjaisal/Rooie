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

pub const cert_key_usage_text = "the server's certificate does not allow digital signatures";
pub const certificate_not_verified_text = "the server's certificate could not be verified";
pub const certificate_invalid_text = "the server's certificate is invalid";
pub const certificate_host_mismatch_text = "the server's certificate does not match the requested host";
pub const certificate_expired_text = "the server's certificate has expired";
pub const certificate_not_yet_valid_text = "the server's certificate is not yet valid";
pub const certificate_issuer_mismatch_text = "the server's certificate issuer does not match";

pub fn errorNameText(name: []const u8) ?[]const u8 {
    const known = [_]struct { []const u8, []const u8 }{
        .{ "TlsCertificateKeyUsageNotAllowed", cert_key_usage_text },
        .{ "TlsCertificateNotVerified", certificate_not_verified_text },
        .{ "CertificateHostMismatch", certificate_host_mismatch_text },
        .{ "CertificateExpired", certificate_expired_text },
        .{ "CertificateNotYetValid", certificate_not_yet_valid_text },
        .{ "CertificateIssuerMismatch", certificate_issuer_mismatch_text },
        .{ "CertificateIssuerNotFound", certificate_issuer_mismatch_text },
        .{ "CertificateSignatureInvalid", certificate_invalid_text },
        .{ "CertificateSignatureInvalidLength", certificate_invalid_text },
        .{ "CertificateSignatureAlgorithmMismatch", certificate_invalid_text },
        .{ "CertificateSignatureAlgorithmUnsupported", certificate_invalid_text },
        .{ "CertificateSignatureNamedCurveUnsupported", certificate_invalid_text },
        .{ "CertificateSignatureUnsupportedBitCount", certificate_invalid_text },
        .{ "CertificatePublicKeyInvalid", certificate_invalid_text },
        .{ "CertificateFieldHasInvalidLength", certificate_invalid_text },
        .{ "CertificateFieldHasWrongDataType", certificate_invalid_text },
        .{ "CertificateHasInvalidBitString", certificate_invalid_text },
        .{ "CertificateHasUnrecognizedObjectId", certificate_invalid_text },
        .{ "UnsupportedCertificateVersion", certificate_invalid_text },
        .{ "CertificateTimeInvalid", certificate_invalid_text },
    };
    for (known) |entry| {
        if (std.mem.eql(u8, entry[0], name)) return entry[1];
    }
    return null;
}

pub fn errorText(err: anyerror) ?[]const u8 {
    return errorNameText(@errorName(err));
}

pub fn isVerificationError(err: anyerror) bool {
    return errorText(err) != null;
}

test "tls_verify: known certificate errors have clear text and unknown errors do not" {
    try std.testing.expectEqualStrings(
        cert_key_usage_text,
        errorText(error.TlsCertificateKeyUsageNotAllowed).?,
    );
    try std.testing.expectEqualStrings(
        cert_key_usage_text,
        errorNameText("TlsCertificateKeyUsageNotAllowed").?,
    );
    try std.testing.expectEqualStrings(
        certificate_not_verified_text,
        errorText(error.TlsCertificateNotVerified).?,
    );
    try std.testing.expectEqualStrings(
        certificate_expired_text,
        errorText(error.CertificateExpired).?,
    );
    try std.testing.expect(isVerificationError(error.TlsCertificateKeyUsageNotAllowed));
    try std.testing.expect(!isVerificationError(error.TlsInitializationFailed));
    try std.testing.expect(errorNameText("ProviderSpecificError") == null);
}
