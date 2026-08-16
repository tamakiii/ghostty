//! Opt-in process-wide counters for controlled terminal energy experiments.
//!
//! Set GHOSTTY_ENERGY_TRACE to an output path. Normal runs pay only a single
//! predictable atomic load at each instrumented event. Experiments use one
//! surface per isolated Ghostty process, so process-wide counters are the
//! desired unit and avoid adding identifiers or ownership to hot paths.

const std = @import("std");

pub const Counter = enum {
    pty_read_calls,
    pty_reads_with_data,
    pty_bytes,
    pty_poll_wakeups,
    pty_bridge_poll_wakeups,
    renderer_notifications,
    renderer_wakeups,
    update_frames,
    draw_frame_calls,
    actual_renders,
    present_last_target,
    gpu_submissions,
    display_link_callbacks,
    display_link_notifications,
};

var enabled: std.atomic.Value(bool) = .init(false);
var output: ?std.Io.File = null;
var trace_io: std.Io = undefined;
var started: std.Io.Timestamp = undefined;
var last_snapshot_second: std.atomic.Value(u64) = .init(0);

var pty_read_calls: std.atomic.Value(u64) = .init(0);
var pty_reads_with_data: std.atomic.Value(u64) = .init(0);
var pty_bytes: std.atomic.Value(u64) = .init(0);
var pty_poll_wakeups: std.atomic.Value(u64) = .init(0);
var pty_bridge_poll_wakeups: std.atomic.Value(u64) = .init(0);
var renderer_notifications: std.atomic.Value(u64) = .init(0);
var renderer_wakeups: std.atomic.Value(u64) = .init(0);
var update_frames: std.atomic.Value(u64) = .init(0);
var draw_frame_calls: std.atomic.Value(u64) = .init(0);
var actual_renders: std.atomic.Value(u64) = .init(0);
var present_last_target: std.atomic.Value(u64) = .init(0);
var gpu_submissions: std.atomic.Value(u64) = .init(0);
var display_link_callbacks: std.atomic.Value(u64) = .init(0);
var display_link_notifications: std.atomic.Value(u64) = .init(0);
var surface_focused: std.atomic.Value(bool) = .init(false);
var surface_visible: std.atomic.Value(bool) = .init(false);
var display_link_running: std.atomic.Value(bool) = .init(false);

pub fn init(io: std.Io, path: ?[:0]const u8) void {
    const value = path orelse return;
    output = std.Io.Dir.cwd().createFile(io, value, .{}) catch return;
    trace_io = io;
    started = std.Io.Timestamp.now(io, .awake);
    enabled.store(true, .release);
    snapshot("start", true);
}

pub fn deinit() void {
    if (!enabled.swap(false, .acq_rel)) return;
    snapshot("final", true);
    if (output) |file| file.close(trace_io);
    output = null;
}

pub inline fn add(counter: Counter, amount: u64) void {
    if (!enabled.load(.monotonic)) return;
    const value = switch (counter) {
        .pty_read_calls => &pty_read_calls,
        .pty_reads_with_data => &pty_reads_with_data,
        .pty_bytes => &pty_bytes,
        .pty_poll_wakeups => &pty_poll_wakeups,
        .pty_bridge_poll_wakeups => &pty_bridge_poll_wakeups,
        .renderer_notifications => &renderer_notifications,
        .renderer_wakeups => &renderer_wakeups,
        .update_frames => &update_frames,
        .draw_frame_calls => &draw_frame_calls,
        .actual_renders => &actual_renders,
        .present_last_target => &present_last_target,
        .gpu_submissions => &gpu_submissions,
        .display_link_callbacks => &display_link_callbacks,
        .display_link_notifications => &display_link_notifications,
    };
    _ = value.fetchAdd(amount, .monotonic);
}

pub inline fn setSurfaceState(focused: bool, visible: bool, display_link: bool) void {
    if (!enabled.load(.monotonic)) return;
    surface_focused.store(focused, .monotonic);
    surface_visible.store(visible, .monotonic);
    display_link_running.store(display_link, .monotonic);
}

/// Write at most one cumulative snapshot per elapsed second. DisplayLink calls
/// this naturally while a visible macOS surface is alive; a CAS ensures that
/// multiple surfaces cannot write concurrently.
pub fn maybeSnapshot() void {
    if (!enabled.load(.monotonic)) return;
    const now = std.Io.Timestamp.now(trace_io, .awake);
    const second: u64 = @intCast(started.durationTo(now).toSeconds());
    const previous = last_snapshot_second.load(.monotonic);
    if (second <= previous) return;
    if (last_snapshot_second.cmpxchgStrong(
        previous,
        second,
        .acq_rel,
        .monotonic,
    ) != null) return;
    snapshot("sample", false);
}

fn snapshot(event: []const u8, force: bool) void {
    if (!force and !enabled.load(.monotonic)) return;
    const file = output orelse return;
    const elapsed_ns = started.durationTo(
        std.Io.Timestamp.now(trace_io, .awake),
    ).toNanoseconds();
    const unix_ns = std.Io.Timestamp.now(trace_io, .real).toNanoseconds();
    var buffer: [2048]u8 = undefined;
    const line = std.fmt.bufPrint(
        &buffer,
        "{{\"event\":\"{s}\",\"unix_ns\":{},\"elapsed_ns\":{}," ++
            "\"pty_read_calls\":{},\"pty_reads_with_data\":{},\"pty_bytes\":{}," ++
            "\"pty_poll_wakeups\":{},\"pty_bridge_poll_wakeups\":{}," ++
            "\"renderer_notifications\":{},\"renderer_wakeups\":{}," ++
            "\"update_frames\":{},\"draw_frame_calls\":{}," ++
            "\"actual_renders\":{},\"present_last_target\":{}," ++
            "\"gpu_submissions\":{},\"display_link_callbacks\":{}," ++
            "\"display_link_notifications\":{}," ++
            "\"surface_focused\":{},\"surface_visible\":{}," ++
            "\"display_link_running\":{}}}\n",
        .{
            event,
            unix_ns,
            elapsed_ns,
            pty_read_calls.load(.monotonic),
            pty_reads_with_data.load(.monotonic),
            pty_bytes.load(.monotonic),
            pty_poll_wakeups.load(.monotonic),
            pty_bridge_poll_wakeups.load(.monotonic),
            renderer_notifications.load(.monotonic),
            renderer_wakeups.load(.monotonic),
            update_frames.load(.monotonic),
            draw_frame_calls.load(.monotonic),
            actual_renders.load(.monotonic),
            present_last_target.load(.monotonic),
            gpu_submissions.load(.monotonic),
            display_link_callbacks.load(.monotonic),
            display_link_notifications.load(.monotonic),
            surface_focused.load(.monotonic),
            surface_visible.load(.monotonic),
            display_link_running.load(.monotonic),
        },
    ) catch return;
    file.writeStreamingAll(trace_io, line) catch {};
}

test "disabled trace is a no-op" {
    init(std.testing.io, null);
    add(.pty_bytes, 1);
    maybeSnapshot();
    deinit();
}
