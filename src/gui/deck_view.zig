const std = @import("std");
const rl = @import("raylib");
const waveform = @import("waveform.zig");
const Track = @import("../audio/track.zig").Track;

const Btn = struct {
    const bg = rl.Color.init(50, 50, 70, 255);
    const hover = rl.Color.init(65, 65, 90, 255);
    const active = rl.Color.init(45, 80, 130, 255);
    const text = rl.Color.init(210, 210, 230, 255);
    const play = rl.Color.init(60, 160, 80, 255);
    const play_hover = rl.Color.init(80, 200, 100, 255);
    const pause = rl.Color.init(200, 160, 50, 255);
    const pause_hover = rl.Color.init(240, 200, 70, 255);
    const debug_on = rl.Color.init(180, 120, 50, 255);
    const debug_on_hover = rl.Color.init(220, 150, 60, 255);
};

const C = struct {
    const panel_bg = rl.Color.init(32, 32, 44, 255);
    const panel_border = rl.Color.init(60, 60, 80, 255);
    const label = rl.Color.init(200, 200, 220, 255);
    const sublabel = rl.Color.init(140, 140, 160, 255);
    const track_text = rl.Color.init(180, 180, 200, 255);
    const time_text = rl.Color.init(100, 200, 255, 255);
    const pitch_text = rl.Color.init(200, 200, 100, 255);
    const playing = rl.Color.init(100, 255, 100, 255);
    const stopped = rl.Color.init(255, 100, 100, 255);
    const debug_badge = rl.Color.init(220, 160, 50, 255);
    const waveform_bg = rl.Color.init(20, 20, 30, 255);
    const waveform_border = rl.Color.init(50, 50, 70, 255);
    const drop_hint = rl.Color.init(100, 100, 130, 255);
};

pub const MAX_PATH = 512;

/// Per-deck display state and track ownership.
pub const DeckState = struct {
    id: usize,
    position_seconds: f64,
    pitch_percent: f64,
    signal_quality: f64,
    format_name: [:0]const u8,
    valid_bits: u32,
    is_playing: bool,
    track_loaded: bool,
    track_duration: f64,
    debug_mode: bool,

    track: ?Track,
    track_name_buf: [128]u8,
    track_name_len: usize,

    load_error: bool,
    load_error_msg: [:0]const u8,
    load_requested: bool,

    pub fn init(id: usize) DeckState {
        var state = DeckState{
            .id = id,
            .position_seconds = 0.0,
            .pitch_percent = 0.0,
            .signal_quality = 0.0,
            .format_name = "None",
            .valid_bits = 0,
            .is_playing = false,
            .track_loaded = false,
            .track_duration = 0.0,
            .debug_mode = false,
            .track = null,
            .track_name_buf = [_]u8{0} ** 128,
            .track_name_len = 0,
            .load_error = false,
            .load_error_msg = "",
            .load_requested = false,
        };
        const no_track = "No track loaded";
        @memcpy(state.track_name_buf[0..no_track.len], no_track);
        state.track_name_len = no_track.len;
        return state;
    }

    pub fn deinit(self: *DeckState) void {
        if (self.track) |*t| {
            t.deinit();
        }
    }

    pub fn getTrackName(self: *const DeckState) [:0]const u8 {
        return @ptrCast(self.track_name_buf[0..self.track_name_len :0]);
    }

    pub fn loadTrack(self: *DeckState, allocator: std.mem.Allocator, path: []const u8) void {
        if (self.track) |*t| {
            t.deinit();
            self.track = null;
        }
        self.load_error = false;
        self.is_playing = false;
        self.position_seconds = 0.0;

        const loaded = Track.load(allocator, path) catch {
            self.load_error = true;
            self.load_error_msg = "Failed to load file";
            self.track_loaded = false;
            setTrackName(self, "Load failed");
            return;
        };
        self.track = loaded;
        self.track_loaded = true;
        self.track_duration = loaded.getDuration();

        const basename = extractFilename(path);
        setTrackName(self, basename);
    }

    pub fn togglePlay(self: *DeckState) void {
        if (!self.track_loaded) return;
        self.is_playing = !self.is_playing;
    }

    pub fn toggleDebug(self: *DeckState) void {
        self.debug_mode = !self.debug_mode;
        if (self.debug_mode) {
            self.format_name = "DEBUG";
            self.signal_quality = 1.0;
        } else {
            self.format_name = "None";
            self.signal_quality = 0.0;
        }
    }

    /// Advance playback position in debug mode (called each frame).
    pub fn updateDebug(self: *DeckState, dt: f64) void {
        if (!self.debug_mode or !self.is_playing or !self.track_loaded) return;
        self.position_seconds += dt;
        if (self.position_seconds >= self.track_duration) {
            self.position_seconds = 0.0;
            self.is_playing = false;
        }
        self.pitch_percent = 0.0;
    }
};

fn setTrackName(deck: *DeckState, name: []const u8) void {
    const len = @min(name.len, deck.track_name_buf.len - 1);
    @memcpy(deck.track_name_buf[0..len], name[0..len]);
    deck.track_name_buf[len] = 0;
    deck.track_name_len = len;
}

fn extractFilename(path: []const u8) []const u8 {
    var i = path.len;
    while (i > 0) {
        i -= 1;
        if (path[i] == '/' or path[i] == '\\') {
            return path[i + 1 ..];
        }
    }
    return path;
}

/// Render a single deck panel at the given position and size.
pub fn render(deck: *DeckState, x: i32, y: i32, width: i32, height: i32) void {
    rl.drawRectangle(x, y, width, height, C.panel_bg);
    rl.drawRectangleLines(x, y, width, height, C.panel_border);

    const label: [:0]const u8 = if (deck.id == 0) "DECK A" else "DECK B";
    rl.drawText(label, x + 10, y + 10, 20, C.label);

    if (deck.debug_mode) {
        rl.drawText("[DEBUG]", x + 90, y + 14, 14, C.debug_badge);
    }

    renderTransportButtons(deck, x + width - 220, y + 8);
    renderTrackInfo(deck, x + 10, y + 40, width - 20);
    renderTimecodeInfo(deck, x + 10, y + 100, width - 20);
    renderWaveformArea(deck, x + 10, y + 160, width - 20, height - 240);
    renderBottomBar(deck, x + 10, y + height - 70, width - 20);
}

fn renderTransportButtons(deck: *DeckState, x: i32, y: i32) void {
    const bw: i32 = 60;
    const bh: i32 = 26;
    const gap: i32 = 6;

    const play_label: [:0]const u8 = if (deck.is_playing) "Pause" else "Play";
    const play_bg = if (deck.is_playing) Btn.pause else Btn.play;
    const play_bg_h = if (deck.is_playing) Btn.pause_hover else Btn.play_hover;
    if (button(x, y, bw, bh, play_label, play_bg, play_bg_h)) {
        deck.togglePlay();
    }

    if (button(x + bw + gap, y, bw + 10, bh, "Load", Btn.bg, Btn.hover)) {
        deck.load_requested = true;
    }

    const dbg_bg = if (deck.debug_mode) Btn.debug_on else Btn.bg;
    const dbg_bg_h = if (deck.debug_mode) Btn.debug_on_hover else Btn.hover;
    if (button(x + bw + gap + bw + 10 + gap, y, bw + 10, bh, "Debug", dbg_bg, dbg_bg_h)) {
        deck.toggleDebug();
    }
}

fn renderTrackInfo(deck: *const DeckState, x: i32, y: i32, _: i32) void {
    rl.drawText(deck.getTrackName(), x, y, 14, C.track_text);

    if (deck.load_error) {
        rl.drawText(deck.load_error_msg, x, y + 18, 12, C.stopped);
    }

    const mins: i32 = @intFromFloat(deck.position_seconds / 60.0);
    const secs: i32 = @intFromFloat(@mod(deck.position_seconds, 60.0));
    const total_mins: i32 = @intFromFloat(deck.track_duration / 60.0);
    const total_secs: i32 = @intFromFloat(@mod(deck.track_duration, 60.0));

    var buf: [64]u8 = undefined;
    const time_text = std.fmt.bufPrintZ(
        &buf,
        "{d:0>2}:{d:0>2} / {d:0>2}:{d:0>2}",
        .{ mins, secs, total_mins, total_secs },
    ) catch "00:00 / 00:00";
    rl.drawText(time_text, x, y + 20, 24, C.time_text);
}

fn renderTimecodeInfo(deck: *const DeckState, x: i32, y: i32, width: i32) void {
    rl.drawText(deck.format_name, x, y, 14, C.sublabel);

    if (!deck.debug_mode and deck.valid_bits > 0) {
        var vb_buf: [32]u8 = undefined;
        const vb_text = std.fmt.bufPrintZ(&vb_buf, "bits: {d}/24", .{deck.valid_bits}) catch "";
        const vb_col = if (deck.valid_bits >= 24) C.playing else rl.Color.init(200, 180, 80, 255);
        rl.drawText(vb_text, x + width - 120, y + 2, 12, vb_col);
    }

    var buf: [64]u8 = undefined;
    const pitch_text = std.fmt.bufPrintZ(&buf, "Pitch: {d:.1}%", .{deck.pitch_percent}) catch "Pitch: 0.0%";
    rl.drawText(pitch_text, x, y + 20, 16, C.pitch_text);

    const status: [:0]const u8 = if (deck.is_playing) "PLAYING" else "STOPPED";
    const status_color = if (deck.is_playing) C.playing else C.stopped;
    rl.drawText(status, x + 200, y + 20, 16, status_color);
}

fn renderWaveformArea(deck: *const DeckState, x: i32, y: i32, width: i32, height: i32) void {
    rl.drawRectangle(x, y, width, height, C.waveform_bg);
    rl.drawRectangleLines(x, y, width, height, C.waveform_border);

    if (deck.track) |*t| {
        const overview_samples = t.samples;
        waveform.renderTrackOverview(
            overview_samples,
            deck.position_seconds,
            deck.track_duration,
            x,
            y,
            width,
            height,
        );
    } else {
        waveform.renderPlaceholder(x, y, width, height);
        rl.drawText("Drop audio file here", x + @divTrunc(width, 2) - 70, y + @divTrunc(height, 2) + 12, 13, C.drop_hint);
    }
}

fn renderBottomBar(deck: *const DeckState, x: i32, y: i32, width: i32) void {
    rl.drawText("Signal:", x, y, 14, C.sublabel);

    const meter_x = x + 60;
    const meter_width = width - 60;
    const meter_height: i32 = 16;

    rl.drawRectangle(meter_x, y, meter_width, meter_height, rl.Color.init(40, 40, 50, 255));

    const fill_width: i32 = @intFromFloat(@as(f64, @floatFromInt(meter_width)) * deck.signal_quality);
    const meter_color = if (deck.signal_quality > 0.8)
        rl.Color.init(100, 255, 100, 255)
    else if (deck.signal_quality > 0.4)
        rl.Color.init(255, 200, 50, 255)
    else
        rl.Color.init(255, 80, 80, 255);

    rl.drawRectangle(meter_x, y, fill_width, meter_height, meter_color);
}

fn button(x: i32, y: i32, w: i32, h: i32, label: [:0]const u8, bg: rl.Color, bg_hover: rl.Color) bool {
    const mouse = rl.getMousePosition();
    const mx: i32 = @intFromFloat(mouse.x);
    const my: i32 = @intFromFloat(mouse.y);
    const hovered = mx >= x and mx < x + w and my >= y and my < y + h;

    const color = if (hovered) bg_hover else bg;
    rl.drawRectangle(x, y, w, h, color);
    rl.drawRectangleLines(x, y, w, h, rl.Color.init(80, 80, 100, 255));

    const text_w = rl.measureText(label, 13);
    rl.drawText(label, x + @divTrunc(w - text_w, 2), y + 6, 13, Btn.text);

    return hovered and rl.isMouseButtonPressed(.left);
}
