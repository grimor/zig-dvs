const std = @import("std");
const rl = @import("raylib");
const deck_view = @import("deck_view.zig");
const waveform = @import("waveform.zig");
const controls = @import("controls.zig");
const settings = @import("settings.zig");
const engine_mod = @import("../audio/engine.zig");
const dvs = @import("dvs");

const WINDOW_WIDTH = 1280;
const WINDOW_HEIGHT = 720;
const TARGET_FPS = 60;
const TC_BUF_SIZE = 16384;
/// Keep in sync with engine.zig MIN_PLAY_PITCH (gate + pitch-only path).
const VINYL_MIN_PITCH: f64 = 0.068;
/// Min capture peak (~-38 dBFS) — no vinyl control without line input.
const MIN_DVS_LINE_PEAK: f32 = 0.012;
/// Min timecode carrier envelope (see Timecoder ref_level).
const MIN_DVS_CARRIER: f64 = 0.008;

/// Application state holding all deck instances and shared resources.
pub const AppState = struct {
    allocator: std.mem.Allocator,
    decks: [2]deck_view.DeckState,
    active_deck: usize,
    settings: settings.SettingsState,
    engine: engine_mod.PlaybackEngine,
    prev_settings_visible: bool,
    show_file_prompt: bool,
    file_prompt_deck: usize,
    file_path_buf: [deck_view.MAX_PATH]u8,
    file_path_len: usize,
    timecoder: ?*dvs.timecoder.Timecoder,
    tc_format: *const dvs.formats.TimecodeDef,

    pub fn init(allocator: std.mem.Allocator) AppState {
        return .{
            .allocator = allocator,
            .decks = .{
                deck_view.DeckState.init(0),
                deck_view.DeckState.init(1),
            },
            .active_deck = 0,
            .settings = settings.SettingsState.init(),
            .engine = engine_mod.PlaybackEngine.init(),
            .prev_settings_visible = false,
            .show_file_prompt = false,
            .file_prompt_deck = 0,
            .file_path_buf = [_]u8{0} ** deck_view.MAX_PATH,
            .file_path_len = 0,
            .timecoder = null,
            .tc_format = &dvs.formats.serato_cd,
        };
    }

    pub fn deinit(self: *AppState) void {
        if (self.timecoder) |tc| {
            tc.deinit();
            self.allocator.destroy(tc);
            self.timecoder = null;
        }
        self.engine.deinit();
        for (&self.decks) |*d| {
            d.deinit();
        }
        self.settings.deinit();
    }

    pub fn initTimecoder(self: *AppState) void {
        if (self.timecoder) |old| {
            old.deinit();
            self.allocator.destroy(old);
            self.timecoder = null;
        }
        const tc = self.allocator.create(dvs.timecoder.Timecoder) catch return;
        tc.* = dvs.timecoder.Timecoder.init(self.allocator, self.tc_format, 44100, 1.0) catch {
            self.allocator.destroy(tc);
            return;
        };
        self.timecoder = tc;
    }

    pub fn openFilePrompt(self: *AppState, deck_id: usize) void {
        self.show_file_prompt = true;
        self.file_prompt_deck = deck_id;
        self.file_path_buf = [_]u8{0} ** deck_view.MAX_PATH;
        self.file_path_len = 0;
    }

    pub fn closeFilePrompt(self: *AppState) void {
        self.show_file_prompt = false;
    }

    pub fn confirmFilePrompt(self: *AppState) void {
        if (self.file_path_len > 0) {
            const path = self.file_path_buf[0..self.file_path_len];
            self.loadFileToDeck(self.file_prompt_deck, path);
        }
        self.show_file_prompt = false;
    }

    pub fn loadFileToDeck(self: *AppState, deck_id: usize, path: []const u8) void {
        self.engine.clearDeckTrack(deck_id);
        self.decks[deck_id].loadTrack(self.allocator, path);
        if (self.decks[deck_id].track) |*t| {
            self.engine.setDeckTrack(deck_id, t.samples.ptr, t.samples.len, t.frame_count, t.sample_rate, t.channels);
            // Arm for vinyl: audio still only runs when DVS line + carrier are present.
            self.decks[deck_id].is_playing = true;
        }
    }

    fn restartAudioDevices(self: *AppState) void {
        self.engine.stopDevice();
        const play_dev = self.settings.getSelectedPlaybackDevice();
        const play_id: ?*const anyopaque = if (play_dev) |d| @ptrCast(&d.id) else null;
        self.engine.startDevice(play_id) catch {};

        self.engine.stopCapture();
        const cap_dev = self.settings.getSelectedCaptureDevice();
        const cap_id: ?*const anyopaque = if (cap_dev) |d| @ptrCast(&d.id) else null;
        self.engine.startCapture(cap_id) catch {};

        const new_format = self.settings.getSelectedFormat();
        if (new_format != self.tc_format) {
            self.tc_format = new_format;
            self.initTimecoder();
        }
    }
};

/// Main GUI entry point.
pub fn run(allocator: std.mem.Allocator) !void {
    rl.initWindow(WINDOW_WIDTH, WINDOW_HEIGHT, "zig-dvs | Digital Vinyl System");
    defer rl.closeWindow();

    rl.setTargetFPS(TARGET_FPS);

    var state = AppState.init(allocator);
    defer state.deinit();

    state.engine.startDevice(null) catch {};
    state.initTimecoder();

    while (!rl.windowShouldClose()) {
        update(&state);
        render(&state);
    }
}

fn update(state: *AppState) void {
    controls.handleInput(state);
    handleFileDrop(state);

    if (state.prev_settings_visible and !state.settings.visible) {
        state.restartAudioDevices();
    }
    state.prev_settings_visible = state.settings.visible;

    processTimecode(state);

    for (&state.decks, 0..) |*d, i| {
        if (d.load_requested) {
            d.load_requested = false;
            state.openFilePrompt(i);
        }
        syncDeckToEngine(state, d, i);
    }
}

/// Drain captured audio from the engine, feed it to the timecoder, and push
/// the decoded position/pitch to the engine's vinyl control for the active deck.
fn processTimecode(state: *AppState) void {
    var buf: [TC_BUF_SIZE]f32 = undefined;
    const n = state.engine.drainCapturedAudio(&buf);

    const tc = state.timecoder orelse {
        const input_levels = state.engine.getInputLevels();
        for (&state.decks) |*d| {
            if (!d.debug_mode) d.signal_quality = @floatCast(input_levels.peak());
        }
        return;
    };

    if (n > 0) {
        tc.submitF32(buf[0..n], n / 2);
    }

    const deck_id = state.active_deck;
    const other_id: usize = if (deck_id == 0) 1 else 0;
    state.engine.setDeckVinylActive(other_id, false);

    const d = &state.decks[deck_id];

    const quality: f64 = tc.getSignalQuality();

    if (!d.debug_mode) {
        d.signal_quality = quality;
    }

    if (!d.debug_mode) {
        const od = &state.decks[other_id];
        if (!od.debug_mode) od.signal_quality = quality;
    }

    d.valid_bits = tc.getValidCounter();

    if (d.debug_mode or !d.track_loaded) {
        state.engine.setDeckVinylActive(deck_id, false);
        return;
    }

    d.format_name = state.tc_format.desc;

    const tc_pitch = tc.getPitch();
    d.pitch_percent = (tc_pitch - 1.0) * 100.0;

    // User Play = armed; no audio until real DVS is present (line + carrier).
    if (!d.is_playing) {
        state.engine.setDeckVinylActive(deck_id, false);
        return;
    }

    const line_ok = state.engine.getInputLevels().peak() >= MIN_DVS_LINE_PEAK;
    const carrier_ok = tc.getCarrierLevel() >= MIN_DVS_CARRIER;
    const has_dvs = line_ok and carrier_ok;

    if (!has_dvs) {
        state.engine.setDeckVinylActive(deck_id, false);
        return;
    }

    if (tc.getPosition()) |tc_pos| {
        const resolution = state.tc_format.resolution;
        const sr: f64 = @floatFromInt(d.track.?.sample_rate);
        const tc_seconds = @as(f64, @floatFromInt(tc_pos)) / resolution;
        const target_frames = tc_seconds * sr;

        state.engine.setDeckVinyl(deck_id, target_frames, tc_pitch, true);

        d.position_seconds = state.engine.getDeckPositionSeconds(deck_id);
    } else if (@abs(tc_pitch) > VINYL_MIN_PITCH) {
        // No LFSR position lock yet — still follow stylus speed (real vinyl often lacks continuous lock).
        state.engine.setDeckVinyl(deck_id, 0, tc_pitch, false);
        d.position_seconds = state.engine.getDeckPositionSeconds(deck_id);
    } else {
        state.engine.setDeckVinylActive(deck_id, false);
    }
}

fn syncDeckToEngine(state: *AppState, d: *deck_view.DeckState, i: usize) void {
    if (!state.engine.device_initialized) {
        const dt: f64 = @floatCast(rl.getFrameTime());
        d.updateDebug(dt);
        return;
    }

    if (!d.debug_mode) return;

    const should_play = d.is_playing and d.track_loaded;
    state.engine.setDeckPlaying(i, should_play);

    if (should_play) {
        d.position_seconds = state.engine.getDeckPositionSeconds(i);
        if (!state.engine.isDeckPlaying(i)) {
            d.is_playing = false;
            d.position_seconds = 0.0;
        }
    }
}

fn handleFileDrop(state: *AppState) void {
    if (rl.isFileDropped()) {
        const dropped = rl.loadDroppedFiles();
        defer rl.unloadDroppedFiles(dropped);

        if (dropped.count > 0) {
            const raw_path: [*:0]const u8 = @ptrCast(dropped.paths[0]);
            const path = std.mem.span(raw_path);

            const mouse = rl.getMousePosition();
            const deck_id: usize = if (mouse.x < @as(f32, @floatFromInt(WINDOW_WIDTH)) / 2.0) 0 else 1;

            state.loadFileToDeck(deck_id, path);
        }
    }
}

fn render(state: *AppState) void {
    rl.beginDrawing();
    defer rl.endDrawing();

    rl.clearBackground(rl.Color.init(24, 24, 32, 255));

    renderHeader(state);

    const deck_width = WINDOW_WIDTH / 2 - 20;
    const deck_height = WINDOW_HEIGHT - 120;

    deck_view.render(&state.decks[0], 10, 80, deck_width, deck_height);
    deck_view.render(&state.decks[1], WINDOW_WIDTH / 2 + 10, 80, deck_width, deck_height);

    renderStatusBar(state);

    settings.render(&state.settings, WINDOW_WIDTH, WINDOW_HEIGHT);

    if (state.show_file_prompt) {
        renderFilePrompt(state);
    }
}

fn renderHeader(state: *AppState) void {
    rl.drawText("zig-dvs", 10, 10, 30, rl.Color.init(100, 200, 255, 255));
    rl.drawText("Digital Vinyl System", 10, 45, 16, rl.Color.init(160, 160, 180, 255));

    const gear_x: i32 = WINDOW_WIDTH - 120;
    const gear_y: i32 = 15;
    const gear_w: i32 = 100;
    const gear_h: i32 = 30;

    const mouse = rl.getMousePosition();
    const mx: i32 = @intFromFloat(mouse.x);
    const my: i32 = @intFromFloat(mouse.y);
    const hovered = mx >= gear_x and mx < gear_x + gear_w and my >= gear_y and my < gear_y + gear_h;

    const btn_color = if (state.settings.visible)
        rl.Color.init(60, 90, 140, 255)
    else if (hovered)
        rl.Color.init(50, 60, 85, 255)
    else
        rl.Color.init(40, 40, 56, 255);

    rl.drawRectangle(gear_x, gear_y, gear_w, gear_h, btn_color);
    rl.drawRectangleLines(gear_x, gear_y, gear_w, gear_h, rl.Color.init(70, 70, 95, 255));
    rl.drawText("Settings", gear_x + 14, gear_y + 8, 14, rl.Color.init(200, 200, 220, 255));

    if (hovered and rl.isMouseButtonPressed(.left)) {
        state.settings.toggle();
    }
}

fn renderStatusBar(state: *AppState) void {
    const y = WINDOW_HEIGHT - 30;
    rl.drawRectangle(0, y, WINDOW_WIDTH, 30, rl.Color.init(16, 16, 24, 255));

    const capture_devs = state.settings.enumerator.getCaptureDevices();
    const playback_devs = state.settings.enumerator.getPlaybackDevices();

    if (state.settings.selected_capture) |idx| {
        if (idx < capture_devs.len) {
            const name = capture_devs[idx].getName();
            var buf: [128]u8 = undefined;
            const txt = std.fmt.bufPrintZ(&buf, "IN: {s}", .{name}) catch "IN: ?";
            rl.drawText(txt, 10, y + 8, 12, rl.Color.init(100, 200, 255, 255));
        }
    } else {
        rl.drawText("IN: [none]", 10, y + 8, 12, rl.Color.init(120, 120, 140, 255));
    }

    renderInputMeter(state, 350, y + 6);

    if (state.settings.selected_playback) |idx| {
        if (idx < playback_devs.len) {
            const name = playback_devs[idx].getName();
            var buf: [128]u8 = undefined;
            const txt = std.fmt.bufPrintZ(&buf, "OUT: {s}", .{name}) catch "OUT: ?";
            rl.drawText(txt, WINDOW_WIDTH / 2, y + 8, 12, rl.Color.init(100, 255, 100, 255));
        }
    } else {
        rl.drawText("OUT: [none]", WINDOW_WIDTH / 2, y + 8, 12, rl.Color.init(120, 120, 140, 255));
    }

    const engine_txt: [:0]const u8 = if (state.engine.device_initialized) "Audio: OK" else "Audio: OFF";
    const engine_col = if (state.engine.device_initialized)
        rl.Color.init(100, 255, 100, 255)
    else
        rl.Color.init(255, 100, 100, 255);
    rl.drawText(engine_txt, WINDOW_WIDTH - 200, y + 8, 12, engine_col);

    const tc_txt: [:0]const u8 = if (state.timecoder != null) "TC: OK" else "TC: OFF";
    const tc_col = if (state.timecoder != null)
        rl.Color.init(100, 200, 255, 255)
    else
        rl.Color.init(255, 100, 100, 255);
    rl.drawText(tc_txt, WINDOW_WIDTH - 280, y + 8, 12, tc_col);

    const deck_label: [:0]const u8 = if (state.active_deck == 0) "Active: A" else "Active: B";
    rl.drawText(deck_label, WINDOW_WIDTH - 100, y + 8, 12, rl.Color.init(200, 200, 220, 255));
}

fn renderInputMeter(state: *AppState, x: i32, y: i32) void {
    const levels = state.engine.getInputLevels();
    const meter_w: i32 = 120;
    const bar_h: i32 = 7;
    const gap: i32 = 2;

    rl.drawRectangle(x, y, meter_w, bar_h, rl.Color.init(30, 30, 40, 255));
    rl.drawRectangle(x, y + bar_h + gap, meter_w, bar_h, rl.Color.init(30, 30, 40, 255));

    const clamped_l = std.math.clamp(levels.left, 0.0, 1.0);
    const clamped_r = std.math.clamp(levels.right, 0.0, 1.0);
    const fill_l: i32 = @intFromFloat(@as(f32, @floatFromInt(meter_w)) * clamped_l);
    const fill_r: i32 = @intFromFloat(@as(f32, @floatFromInt(meter_w)) * clamped_r);

    const col_l = levelColor(clamped_l);
    const col_r = levelColor(clamped_r);

    rl.drawRectangle(x, y, fill_l, bar_h, col_l);
    rl.drawRectangle(x, y + bar_h + gap, fill_r, bar_h, col_r);

    rl.drawText("L", x - 10, y, 7, rl.Color.init(120, 120, 140, 255));
    rl.drawText("R", x - 10, y + bar_h + gap, 7, rl.Color.init(120, 120, 140, 255));

    if (!state.engine.capture_initialized) {
        rl.drawText("no capture", x + 20, y + 2, 10, rl.Color.init(80, 80, 100, 255));
    }
}

fn levelColor(level: f32) rl.Color {
    if (level > 0.9) return rl.Color.init(255, 60, 60, 255);
    if (level > 0.6) return rl.Color.init(255, 200, 50, 255);
    return rl.Color.init(80, 200, 80, 255);
}

/// File path input prompt overlay.
fn renderFilePrompt(state: *AppState) void {
    const dimmer = rl.Color.init(0, 0, 0, 160);
    rl.drawRectangle(0, 0, WINDOW_WIDTH, WINDOW_HEIGHT, dimmer);

    const pw: i32 = 600;
    const ph: i32 = 180;
    const px = @divTrunc(WINDOW_WIDTH - pw, 2);
    const py = @divTrunc(WINDOW_HEIGHT - ph, 2);

    rl.drawRectangle(px, py, pw, ph, rl.Color.init(30, 30, 42, 250));
    rl.drawRectangleLines(px, py, pw, ph, rl.Color.init(80, 80, 110, 255));

    const deck_label: [:0]const u8 = if (state.file_prompt_deck == 0) "Deck A" else "Deck B";
    var title_buf: [64]u8 = undefined;
    const title = std.fmt.bufPrintZ(&title_buf, "Load Track to {s}", .{deck_label}) catch "Load Track";
    rl.drawText(title, px + 16, py + 14, 18, rl.Color.init(100, 200, 255, 255));

    rl.drawText("File path (or drag & drop a file onto the window):", px + 16, py + 46, 13, rl.Color.init(160, 160, 180, 255));

    const input_x = px + 16;
    const input_y = py + 68;
    const input_w = pw - 32;
    const input_h: i32 = 28;

    rl.drawRectangle(input_x, input_y, input_w, input_h, rl.Color.init(20, 20, 30, 255));
    rl.drawRectangleLines(input_x, input_y, input_w, input_h, rl.Color.init(70, 70, 95, 255));

    handleTextInput(state);

    if (state.file_path_len > 0) {
        const display_text: [:0]const u8 = @ptrCast(state.file_path_buf[0..state.file_path_len :0]);
        rl.drawText(display_text, input_x + 4, input_y + 7, 13, rl.Color.init(210, 210, 230, 255));
    } else {
        rl.drawText("Type or paste file path here...", input_x + 4, input_y + 7, 13, rl.Color.init(80, 80, 100, 255));
    }

    const cursor_x = input_x + 4 + @as(i32, @intCast(state.file_path_len)) * 7;
    if (@as(u32, @intFromFloat(rl.getTime() * 2.0)) % 2 == 0) {
        rl.drawRectangle(cursor_x, input_y + 4, 1, input_h - 8, rl.Color.init(200, 200, 255, 255));
    }

    const btn_y = py + 110;
    const btn_h: i32 = 32;
    const btn_w: i32 = 90;

    if (promptButton(px + pw - btn_w - 16 - btn_w - 10, btn_y, btn_w, btn_h, "Cancel")) {
        state.closeFilePrompt();
    }
    if (promptButton(px + pw - btn_w - 16, btn_y, btn_w, btn_h, "Load")) {
        state.confirmFilePrompt();
    }

    rl.drawText("Supported: .mp3, .wav, .flac, .ogg", px + 16, btn_y + 10, 12, rl.Color.init(100, 100, 120, 255));
}

fn handleTextInput(state: *AppState) void {
    const ctrl = rl.isKeyDown(.left_control) or rl.isKeyDown(.right_control);

    if (ctrl and rl.isKeyPressed(.v)) {
        const clip: [:0]const u8 = rl.getClipboardText();
        if (clip.len > 0) {
            const space = deck_view.MAX_PATH - 1 - state.file_path_len;
            const copy_len = @min(clip.len, space);
            if (copy_len > 0) {
                @memcpy(state.file_path_buf[state.file_path_len .. state.file_path_len + copy_len], clip[0..copy_len]);
                state.file_path_len += copy_len;
                state.file_path_buf[state.file_path_len] = 0;
            }
        }
        return;
    }

    if (rl.isKeyPressed(.backspace) and state.file_path_len > 0) {
        state.file_path_len -= 1;
        state.file_path_buf[state.file_path_len] = 0;
    }

    if (rl.isKeyPressed(.enter)) {
        state.confirmFilePrompt();
        return;
    }

    const ch = rl.getCharPressed();
    if (ch > 0 and ch < 128 and state.file_path_len < deck_view.MAX_PATH - 1) {
        state.file_path_buf[state.file_path_len] = @intCast(ch);
        state.file_path_len += 1;
        state.file_path_buf[state.file_path_len] = 0;
    }
}

fn promptButton(x: i32, y: i32, w: i32, h: i32, label: [:0]const u8) bool {
    const mouse = rl.getMousePosition();
    const mx: i32 = @intFromFloat(mouse.x);
    const my: i32 = @intFromFloat(mouse.y);
    const hovered = mx >= x and mx < x + w and my >= y and my < y + h;

    const bg = if (hovered) rl.Color.init(60, 60, 85, 255) else rl.Color.init(45, 45, 65, 255);
    rl.drawRectangle(x, y, w, h, bg);
    rl.drawRectangleLines(x, y, w, h, rl.Color.init(80, 80, 100, 255));

    const tw = rl.measureText(label, 14);
    rl.drawText(label, x + @divTrunc(w - tw, 2), y + 9, 14, rl.Color.init(210, 210, 230, 255));

    return hovered and rl.isMouseButtonPressed(.left);
}
