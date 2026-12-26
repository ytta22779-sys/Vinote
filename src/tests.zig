const std = @import("std");
const model = @import("model.zig");
const updater = @import("update.zig");

test "markdown shortcuts recognize block types" {
    const cases = .{
        .{ "# Title", model.BlockKind.h1, 2 },
        .{ "## Section", model.BlockKind.h2, 3 },
        .{ "- Item", model.BlockKind.bullet, 2 },
        .{ "[ ] Task", model.BlockKind.todo, 4 },
        .{ "> Quote", model.BlockKind.quote, 2 },
        .{ "!! Note", model.BlockKind.callout, 3 },
    };

    inline for (cases) |case| {
        const shortcut = model.detectShortcut(case.@"0").?;
        try std.testing.expectEqual(case.@"1", shortcut.kind);
        try std.testing.expectEqual(case.@"2", shortcut.strip);
    }
    try std.testing.expect(model.detectShortcut("not a shortcut") == null);
}

test "workspace persists page content as markdown and tracks tasks" {
    var workspace = model.Workspace.init(std.testing.allocator);
    defer workspace.deinit();

    const page = try workspace.createPage("Project notes", .file, model.no_cover, 100);
    try workspace.setBlockText(&page.blocks.items[0], "Overview");
    _ = try workspace.addBlock(page, page.blocks.items.len, .h2, "Next steps");
    const task = try workspace.addBlock(page, page.blocks.items.len, .todo, "Ship the release");
    task.setTodoStatus(.done);

    const counts = workspace.taskCounts();
    try std.testing.expectEqual(@as(usize, 1), counts.done);
    try std.testing.expectEqual(@as(usize, 1), counts.total);

    const markdown = try workspace.toMarkdown(page, std.testing.allocator);
    defer std.testing.allocator.free(markdown);
    try std.testing.expectEqualStrings(
        "# Project notes\n\nOverview\n\n## Next steps\n\n- [x] Ship the release\n",
        markdown,
    );

    workspace.trashPage(page.id, 200);
    try std.testing.expectEqual(@as(usize, 1), workspace.countTrashed());
    try std.testing.expectEqual(@as(usize, 0), workspace.taskCounts().total);
    workspace.restorePage(page.id, 300);
    try std.testing.expectEqual(@as(usize, 0), workspace.countTrashed());
}

test "updater helpers are part of the test suite" {
    try std.testing.expect(updater.isNewerVersion("1.0.0", "0.9.9"));
}
