//! GitHub Releases updater. Downloads are user-triggered, checksummed, and
//! staged in the per-user data directory so the running executable is never
//! overwritten.
const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;

const api_url = "https://api.github.com/repos/ytta22779-sys/Vinote/releases/latest";
const checksum_asset_name = "SHA256SUMS";

pub const Result = union(enum) {
    up_to_date: []const u8,
    staged: struct {
        version: []const u8,
        executable_path: []const u8,
    },
};

const ReleaseAsset = struct {
    name: []const u8,
    browser_download_url: []const u8,
};

const Release = struct {
    tag_name: []const u8,
    assets: []const ReleaseAsset,
};

pub fn stageLatest(
    gpa: Allocator,
    io: std.Io,
    environ: *const std.process.Environ.Map,
    data_dir: []const u8,
    current_version: []const u8,
) !Result {
    var proxy_arena = std.heap.ArenaAllocator.init(gpa);
    defer proxy_arena.deinit();

    var client: std.http.Client = .{ .allocator = gpa, .io = io };
    defer client.deinit();
    try client.initDefaultProxies(proxy_arena.allocator(), environ);

    const release_json = try fetchBody(gpa, &client, api_url);
    defer gpa.free(release_json);
    const parsed = try std.json.parseFromSlice(Release, gpa, release_json, .{
        .ignore_unknown_fields = true,
    });
    defer parsed.deinit();
    const release = parsed.value;

    if (!isSafeVersion(release.tag_name)) return error.InvalidReleaseVersion;
    if (!isNewerVersion(release.tag_name, current_version)) {
        return .{ .up_to_date = try gpa.dupe(u8, release.tag_name) };
    }

    const asset_name = updateAssetName() orelse return error.UnsupportedPlatform;
    const binary_asset = findAsset(release.assets, asset_name) orelse return error.ReleaseAssetMissing;
    const checksums_asset = findAsset(release.assets, checksum_asset_name) orelse return error.ChecksumAssetMissing;

    const checksums = try fetchBody(gpa, &client, checksums_asset.browser_download_url);
    defer gpa.free(checksums);
    const checksum = checksumForAsset(checksums, asset_name) orelse return error.ChecksumMissing;

    const binary = try fetchBody(gpa, &client, binary_asset.browser_download_url);
    defer gpa.free(binary);
    if (!verifySha256(binary, checksum)) return error.ChecksumMismatch;

    const version_dir = try std.fs.path.join(gpa, &.{ data_dir, "updates", release.tag_name });
    defer gpa.free(version_dir);
    try std.Io.Dir.cwd().createDirPath(io, version_dir);

    const executable_relative_path = stagedExecutableRelativePath() orelse return error.UnsupportedPlatform;
    const executable_path = try std.fs.path.join(gpa, &.{ version_dir, executable_relative_path });
    defer gpa.free(executable_path);
    if (comptime builtin.os.tag == .macos) {
        const archive_path = try std.fs.path.join(gpa, &.{ version_dir, asset_name });
        defer gpa.free(archive_path);
        try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = archive_path, .data = binary });
        try extractMacApp(io, archive_path, version_dir);
    } else {
        try std.Io.Dir.cwd().writeFile(io, .{
            .sub_path = executable_path,
            .data = binary,
            .flags = .{ .permissions = std.Io.File.Permissions.executable_file },
        });
    }

    const update_dir = try std.fs.path.join(gpa, &.{ data_dir, "updates" });
    defer gpa.free(update_dir);
    const version_file = try std.fs.path.join(gpa, &.{ update_dir, "current-version" });
    defer gpa.free(version_file);
    const pending_file = try std.fs.path.join(gpa, &.{ update_dir, "current-version.tmp" });
    defer gpa.free(pending_file);

    const version_line = try std.fmt.allocPrint(gpa, "{s}\n", .{release.tag_name});
    defer gpa.free(version_line);
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = pending_file, .data = version_line });
    std.Io.Dir.deleteFileAbsolute(io, version_file) catch |err| switch (err) {
        error.FileNotFound => {},
        else => return err,
    };
    try std.Io.Dir.renameAbsolute(pending_file, version_file, io);

    return .{ .staged = .{
        .version = try gpa.dupe(u8, release.tag_name),
        .executable_path = try gpa.dupe(u8, executable_path),
    } };
}

/// Launches a previously staged version when the user starts an older binary.
/// Returns true only after a replacement process has been started successfully.
pub fn launchStagedIfNewer(
    gpa: Allocator,
    io: std.Io,
    data_dir: []const u8,
    current_version: []const u8,
    args: []const []const u8,
) !bool {
    const version_path = try std.fs.path.join(gpa, &.{ data_dir, "updates", "current-version" });
    defer gpa.free(version_path);
    const version_bytes = std.Io.Dir.cwd().readFileAlloc(io, version_path, gpa, .limited(128)) catch |err| switch (err) {
        error.FileNotFound => return false,
        else => {
            std.log.err("cannot read staged update version: {}", .{err});
            return false;
        },
    };
    defer gpa.free(version_bytes);

    const version = std.mem.trim(u8, version_bytes, " \t\r\n");
    if (!isSafeVersion(version) or !isNewerVersion(version, current_version)) return false;

    if (updateAssetName() == null) return false;
    const executable_relative_path = stagedExecutableRelativePath() orelse return false;
    const executable_path = try std.fs.path.join(gpa, &.{
        data_dir,
        "updates",
        version,
        executable_relative_path,
    });
    defer gpa.free(executable_path);
    var executable = std.Io.Dir.cwd().openFile(io, executable_path, .{}) catch |err| {
        std.log.err("staged update executable is unavailable: {}", .{err});
        return false;
    };
    executable.close(io);

    var child_args: std.ArrayList([]const u8) = .empty;
    defer child_args.deinit(gpa);
    try child_args.append(gpa, executable_path);
    if (args.len > 1) try child_args.appendSlice(gpa, args[1..]);

    _ = std.process.spawn(io, .{ .argv = child_args.items }) catch |err| {
        std.log.err("cannot launch staged update: {}", .{err});
        return false;
    };
    return true;
}

pub fn isNewerVersion(candidate: []const u8, current: []const u8) bool {
    const next = parseVersion(candidate) orelse return false;
    const old = parseVersion(current) orelse return false;
    if (next.major != old.major) return next.major > old.major;
    if (next.minor != old.minor) return next.minor > old.minor;
    if (next.patch != old.patch) return next.patch > old.patch;
    if (next.prerelease == null) return old.prerelease != null;
    if (old.prerelease == null) return false;
    return comparePrerelease(next.prerelease.?, old.prerelease.?) == .gt;
}

fn comparePrerelease(next: []const u8, old: []const u8) std.math.Order {
    var next_parts = std.mem.splitScalar(u8, next, '.');
    var old_parts = std.mem.splitScalar(u8, old, '.');
    while (true) {
        const next_part = next_parts.next();
        const old_part = old_parts.next();
        if (next_part == null) return if (old_part == null) .eq else .lt;
        if (old_part == null) return .gt;
        const n = next_part.?;
        const o = old_part.?;
        const n_numeric = isNumericIdentifier(n);
        const o_numeric = isNumericIdentifier(o);
        if (n_numeric and o_numeric) {
            const order = compareNumericIdentifiers(n, o);
            if (order != .eq) return order;
        } else if (n_numeric != o_numeric) {
            return if (n_numeric) .lt else .gt;
        } else {
            const order = std.mem.order(u8, n, o);
            if (order != .eq) return order;
        }
    }
}

fn isNumericIdentifier(identifier: []const u8) bool {
    if (identifier.len == 0) return false;
    for (identifier) |ch| {
        if (!std.ascii.isDigit(ch)) return false;
    }
    return true;
}

fn compareNumericIdentifiers(a: []const u8, b: []const u8) std.math.Order {
    const a_trimmed = std.mem.trimStart(u8, a, "0");
    const b_trimmed = std.mem.trimStart(u8, b, "0");
    if (a_trimmed.len != b_trimmed.len) return if (a_trimmed.len > b_trimmed.len) .gt else .lt;
    return std.mem.order(u8, a_trimmed, b_trimmed);
}

pub fn checksumForAsset(manifest: []const u8, asset_name: []const u8) ?[]const u8 {
    var lines = std.mem.splitScalar(u8, manifest, '\n');
    while (lines.next()) |raw_line| {
        const line = std.mem.trim(u8, raw_line, " \t\r");
        const split = std.mem.indexOfAny(u8, line, " \t") orelse continue;
        if (split != 64) continue;

        var file_name = std.mem.trimStart(u8, line[split..], " \t");
        if (std.mem.startsWith(u8, file_name, "*")) file_name = file_name[1..];
        if (std.mem.eql(u8, file_name, asset_name)) return line[0..split];
    }
    return null;
}

pub fn verifySha256(data: []const u8, expected_hex: []const u8) bool {
    if (expected_hex.len != 64) return false;
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(data, &digest, .{});
    const actual_hex = std.fmt.bytesToHex(digest, .lower);
    return std.ascii.eqlIgnoreCase(&actual_hex, expected_hex);
}

fn fetchBody(gpa: Allocator, client: *std.http.Client, url: []const u8) ![]u8 {
    var body: std.Io.Writer.Allocating = .init(gpa);
    defer body.deinit();
    const response = try client.fetch(.{
        .location = .{ .url = url },
        .headers = .{ .user_agent = .{ .override = "Vinote updater" } },
        .response_writer = &body.writer,
    });
    if (response.status != .ok) {
        std.log.err("update server returned HTTP {d} for {s}", .{ @backingInt(response.status), url });
        return error.UpdateRequestFailed;
    }
    return body.toOwnedSlice();
}

fn findAsset(assets: []const ReleaseAsset, name: []const u8) ?ReleaseAsset {
    for (assets) |asset| {
        if (std.mem.eql(u8, asset.name, name)) return asset;
    }
    return null;
}

fn updateAssetName() ?[]const u8 {
    return switch (builtin.os.tag) {
        .windows => if (builtin.cpu.arch == .x86_64) "vinote-windows-x86_64.exe" else null,
        .linux => switch (builtin.cpu.arch) {
            .x86_64 => "vinote-linux-x86_64",
            .aarch64 => "vinote-linux-aarch64",
            else => null,
        },
        .macos => switch (builtin.cpu.arch) {
            .x86_64 => "vinote-macos-x86_64.zip",
            .aarch64 => "vinote-macos-aarch64.zip",
            else => null,
        },
        else => null,
    };
}

fn stagedExecutableRelativePath() ?[]const u8 {
    return if (builtin.os.tag == .macos)
        "Vinote.app/Contents/MacOS/vinote"
    else if (builtin.os.tag == .windows)
        "vinote-windows-x86_64.exe"
    else if (builtin.os.tag == .linux and builtin.cpu.arch == .x86_64)
        "vinote-linux-x86_64"
    else if (builtin.os.tag == .linux and builtin.cpu.arch == .aarch64)
        "vinote-linux-aarch64"
    else
        null;
}

fn extractMacApp(io: std.Io, archive_path: []const u8, destination: []const u8) !void {
    const argv = [_][]const u8{ "/usr/bin/ditto", "-x", "-k", archive_path, destination };
    var child = try std.process.spawn(io, .{ .argv = &argv });
    const term = try child.wait(io);
    if (!term.success()) {
        std.log.err("macOS app archive extraction failed: {}", .{term});
        return error.UpdateExtractionFailed;
    }
}

fn isSafeVersion(version: []const u8) bool {
    return parseVersion(version) != null;
}

const Version = struct {
    major: u64,
    minor: u64,
    patch: u64,
    prerelease: ?[]const u8,
};

fn parseVersion(version_in: []const u8) ?Version {
    const version = if (std.mem.startsWith(u8, version_in, "v")) version_in[1..] else version_in;
    if (version.len == 0) return null;

    const core, const prerelease = if (std.mem.indexOfScalar(u8, version, '-')) |at|
        .{ version[0..at], if (at + 1 < version.len) version[at + 1 ..] else return null }
    else
        .{ version, null };
    var parts = std.mem.splitScalar(u8, core, '.');
    const major = std.fmt.parseInt(u64, parts.next() orelse return null, 10) catch return null;
    const minor = std.fmt.parseInt(u64, parts.next() orelse return null, 10) catch return null;
    const patch = std.fmt.parseInt(u64, parts.next() orelse return null, 10) catch return null;
    if (parts.next() != null) return null;
    if (prerelease) |pre| {
        var identifiers = std.mem.splitScalar(u8, pre, '.');
        while (identifiers.next()) |identifier| {
            if (identifier.len == 0) return null;
            for (identifier) |ch| {
                if (!std.ascii.isAlphanumeric(ch) and ch != '-') return null;
            }
            if (identifier.len > 1 and identifier[0] == '0' and isNumericIdentifier(identifier)) return null;
        }
    }
    return .{ .major = major, .minor = minor, .patch = patch, .prerelease = prerelease };
}

test "version comparison supports release tags and prereleases" {
    try std.testing.expect(isNewerVersion("v1.2.0", "1.1.9"));
    try std.testing.expect(isNewerVersion("1.2.0", "1.2.0-dev"));
    try std.testing.expect(!isNewerVersion("1.2.0-dev", "1.2.0"));
    try std.testing.expect(!isNewerVersion("1.2.0", "v1.2.0"));
    try std.testing.expect(!isNewerVersion("../1.2.0", "1.1.0"));
    try std.testing.expect(isNewerVersion("1.2.0-10", "1.2.0-2"));
    try std.testing.expect(isNewerVersion("1.2.0-alpha.2", "1.2.0-alpha.1"));
    try std.testing.expect(!isNewerVersion("1.2.0-alpha", "1.2.0-alpha.1"));
}

test "checksum manifest matches the exact file name" {
    const manifest =
        \\0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef  vinote-linux-x86_64
        \\abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789 *vinote-windows-x86_64.exe
    ;
    try std.testing.expectEqualStrings(
        "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef",
        checksumForAsset(manifest, "vinote-linux-x86_64").?,
    );
    try std.testing.expect(checksumForAsset(manifest, "vinote-linux-aarch64") == null);
}

test "sha256 verification rejects changed bytes" {
    var raw_digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash("vinote", &raw_digest, .{});
    const digest = std.fmt.bytesToHex(raw_digest, .lower);
    try std.testing.expect(verifySha256("vinote", &digest));
    try std.testing.expect(!verifySha256("vinote!", &digest));
}
