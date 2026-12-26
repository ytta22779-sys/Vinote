const std = @import("std");

const c_flags = [_][]const u8{
    "-std=c++17",
    "-fno-exceptions",
    "-fno-rtti",
    "-DCIMGUI_USE_SDL2",
    "-DCIMGUI_USE_OPENGL3",
    "-DIMGUI_IMPL_API=extern \"C\"",
    "-Wno-deprecated-declarations",
};

const cpp_sources = [_][]const u8{
    "vendor/cimgui/cimgui.cpp",
    "vendor/cimgui/cimgui_impl.cpp",
    "vendor/cimgui/imgui/imgui.cpp",
    "vendor/cimgui/imgui/imgui_draw.cpp",
    "vendor/cimgui/imgui/imgui_widgets.cpp",
    "vendor/cimgui/imgui/imgui_tables.cpp",
    "vendor/cimgui/imgui/imgui_demo.cpp",
    "vendor/cimgui/imgui/backends/imgui_impl_sdl2.cpp",
    "vendor/cimgui/imgui/backends/imgui_impl_opengl3.cpp",
};

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.option(std.builtin.Optimize, "optimize", "Prioritize performance, safety, or binary size (default: ReleaseSafe)") orelse .safe;
    const version = b.option([]const u8, "version", "Application version included in the executable") orelse "0.1.0-dev";
    const sdl_include_path = switch (target.result.os.tag) {
        .windows => "C:/vcpkg/installed/x64-mingw-static/include/SDL2",
        .macos => if (target.result.cpu.arch == .x86_64)
            "/Library/Frameworks/SDL2.framework/Headers"
        else
            "/opt/homebrew/include/SDL2",
        else => "/usr/include/SDL2",
    };
    const build_options = b.addOptions();
    build_options.addOption([]const u8, "version", version);

    // --- C / C++ bindings (Zig 0.17: translate-c is a build step, not @cImport)
    const imgui_bind = b.addTranslateC(.{
        .root_source_file = b.path("src/c.h"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    imgui_bind.addIncludePath(b.path("vendor/cimgui"));
    imgui_bind.addIncludePath(b.path("vendor/cimgui/imgui"));
    imgui_bind.addIncludePath(b.path("vendor/cimgui/imgui/backends"));

    const sdl_bind = b.addTranslateC(.{
        .root_source_file = b.path("src/c_sdl.h"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    sdl_bind.addSystemIncludePath(.{ .cwd_relative = sdl_include_path });
    if (target.result.os.tag == .macos and target.result.cpu.arch == .x86_64) {
        sdl_bind.addSystemFrameworkPath(.{ .cwd_relative = "/Library/Frameworks" });
    }
    if (target.result.os.tag == .windows) {
        sdl_bind.addSystemIncludePath(.{ .cwd_relative = "C:/vcpkg/installed/x64-mingw-static/include" });
    }

    const sys_bind = b.addTranslateC(.{
        .root_source_file = b.path("src/c_sys.h"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });

    const font_assets = b.createModule(.{
        .root_source_file = b.path("assets/fonts.zig"),
        .target = target,
        .optimize = optimize,
    });

    // translate-c (Aro) leaves ImGuiContext as an opaque forward declaration,
    // so its fields/params come out as `[*c]ImGuiContext`, which Zig rejects
    // for opaque types. Rewrite those few occurrences to `?*ImGuiContext`
    // before compiling the generated bindings.
    const is_windows_host = @import("builtin").os.tag == .windows;
    const patch_imgui = if (is_windows_host)
        b.addSystemCommand(&.{ "powershell", "-NoProfile", "-ExecutionPolicy", "Bypass", "-File" })
    else
        b.addSystemCommand(&.{
            "sh",
            "-c",
            "sed -E 's/\\[\\*c\\]ImGuiContext/?*ImGuiContext/g' \"$1\" > \"$2\"",
            "vinote-patch-bindings",
        });
    if (is_windows_host) patch_imgui.addFileArg(b.path(".github/scripts/patch-imgui-bindings.ps1"));
    patch_imgui.addFileArg(imgui_bind.getOutput());
    const imgui_zig = patch_imgui.addOutputFileArg("c.zig");
    const imgui_module = b.createModule(.{
        .root_source_file = imgui_zig,
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });

    const imports = [_]std.Build.Module.Import{
        .{ .name = "Imgui", .module = imgui_module },
        .{ .name = "Sdl", .module = sdl_bind.createModule() },
        .{ .name = "Sys", .module = sys_bind.createModule() },
        .{ .name = "FontAssets", .module = font_assets },
        .{ .name = "BuildOptions", .module = build_options.createModule() },
    };

    const exe = b.addExecutable(.{
        .name = "vinote",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
            .link_libcpp = true,
            .imports = &imports,
        }),
    });
    linkCpp(exe.root_module, target, sdl_include_path);
    b.installArtifact(exe);

    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    run_cmd.addPassthruArgs();
    const run_step = b.step("run", "Run Vinote");
    run_step.dependOn(&run_cmd.step);

    const tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/tests.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
            .link_libcpp = true,
            .imports = &imports,
        }),
    });
    linkCpp(tests.root_module, target, sdl_include_path);
    const run_tests = b.addRunArtifact(tests);
    const test_step = b.step("test", "Run unit tests");
    test_step.dependOn(&run_tests.step);
}

/// Compiles Dear ImGui (C++) with Zig's clang driver and links the C libraries.
fn linkCpp(
    mod: *std.Build.Module,
    resolved_target: std.Build.ResolvedTarget,
    sdl_include_path: []const u8,
) void {
    mod.addIncludePath(mod.owner.path("vendor/cimgui"));
    mod.addIncludePath(mod.owner.path("vendor/cimgui/imgui"));
    mod.addIncludePath(mod.owner.path("vendor/cimgui/imgui/backends"));
    mod.addIncludePath(.{ .cwd_relative = sdl_include_path });
    const target = resolved_target.result;
    if (target.os.tag == .macos and target.cpu.arch == .x86_64) {
        mod.addSystemFrameworkPath(.{ .cwd_relative = "/Library/Frameworks" });
    }
    mod.addCSourceFiles(.{ .files = &cpp_sources, .flags = &c_flags });
    if (target.os.tag == .windows) {
        mod.addLibraryPath(.{ .cwd_relative = "C:/vcpkg/installed/x64-mingw-static/lib" });
    }
    if (target.os.tag == .windows) {
        mod.linkSystemLibrary("SDL2", .{ .preferred_link_mode = .static });
    } else if (target.os.tag == .macos and target.cpu.arch == .x86_64) {
        mod.linkFramework("SDL2", .{});
    } else {
        mod.linkSystemLibrary("SDL2", .{});
    }
    switch (target.os.tag) {
        .windows => mod.linkSystemLibrary("opengl32", .{}),
        .macos => mod.linkFramework("OpenGL", .{}),
        else => mod.linkSystemLibrary("GL", .{}),
    }
    mod.linkSystemLibrary("sqlite3", .{
        .preferred_link_mode = if (target.os.tag == .windows) .static else .dynamic,
    });
}
