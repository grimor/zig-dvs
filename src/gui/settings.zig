const std = @import("std");
const rl = @import("raylib");
const device_mod = @import("../audio/device.zig");
const dvs = @import("dvs");

const PANEL_WIDTH = 600;
const PANEL_HEIGHT = 580;
const ROW_HEIGHT = 28;
const LIST_TOP_OFFSET = 60;
const SECTION_GAP = 20;
const MAX_VISIBLE_ROWS = 6;

const Colors = struct {
    const bg = rl.Color.init(30, 30, 42, 245);
    const border = rl.Color.init(80, 80, 110, 255);
    const header_bg = rl.Color.init(40, 40, 56, 255);
    const title = rl.Color.init(100, 200, 255, 255);
    const section_title = rl.Color.init(180, 180, 210, 255);
    const label = rl.Color.init(160, 160, 180, 255);
    const label_default = rl.Color.init(100, 200, 100, 255);
    const row_even = rl.Color.init(36, 36, 50, 255);
    const row_odd = rl.Color.init(42, 42, 58, 255);
    const row_hover = rl.Color.init(50, 55, 80, 255);
    const row_selected = rl.Color.init(40, 70, 120, 255);
    const close_btn = rl.Color.init(200, 80, 80, 255);
    const close_btn_hover = rl.Color.init(255, 100, 100, 255);
    const dimmer = rl.Color.init(0, 0, 0, 160);
    const refresh_btn = rl.Color.init(80, 160, 80, 255);
    const refresh_hover = rl.Color.init(100, 200, 100, 255);
};

pub const SettingsState = struct {
    visible: bool,
    enumerator: device_mod.DeviceEnumerator,
    selected_capture: ?usize,
    selected_playback: ?usize,
    selected_format: usize,
    capture_scroll: i32,
    playback_scroll: i32,
    devices_scanned: bool,

    pub fn init() SettingsState {
        return .{
            .visible = false,
            .enumerator = device_mod.DeviceEnumerator.init(),
            .selected_capture = null,
            .selected_playback = null,
            .selected_format = 0,
            .capture_scroll = 0,
            .playback_scroll = 0,
            .devices_scanned = false,
        };
    }

    pub fn deinit(self: *SettingsState) void {
        self.enumerator.deinit();
    }

    pub fn toggle(self: *SettingsState) void {
        self.visible = !self.visible;
        if (self.visible and !self.devices_scanned) {
            self.refreshDevices();
        }
    }

    pub fn refreshDevices(self: *SettingsState) void {
        self.enumerator.enumerate() catch {
            self.devices_scanned = false;
            return;
        };
        self.devices_scanned = true;
        self.capture_scroll = 0;
        self.playback_scroll = 0;
    }

    pub fn getSelectedCaptureDevice(self: *const SettingsState) ?*const device_mod.DeviceInfo {
        const idx = self.selected_capture orelse return null;
        const devs = self.enumerator.getCaptureDevices();
        if (idx >= devs.len) return null;
        return &devs[idx];
    }

    pub fn getSelectedPlaybackDevice(self: *const SettingsState) ?*const device_mod.DeviceInfo {
        const idx = self.selected_playback orelse return null;
        const devs = self.enumerator.getPlaybackDevices();
        if (idx >= devs.len) return null;
        return &devs[idx];
    }

    pub fn getSelectedFormat(self: *const SettingsState) *const dvs.formats.TimecodeDef {
        if (self.selected_format < dvs.formats.builtin_formats.len) {
            return dvs.formats.builtin_formats[self.selected_format];
        }
        return dvs.formats.builtin_formats[0];
    }
};

/// Render the settings overlay. Call from within beginDrawing/endDrawing.
pub fn render(state: *SettingsState, screen_w: i32, screen_h: i32) void {
    if (!state.visible) return;

    rl.drawRectangle(0, 0, screen_w, screen_h, Colors.dimmer);

    const px = @divTrunc(screen_w - PANEL_WIDTH, 2);
    const py = @divTrunc(screen_h - PANEL_HEIGHT, 2);

    rl.drawRectangle(px, py, PANEL_WIDTH, PANEL_HEIGHT, Colors.bg);
    rl.drawRectangleLines(px, py, PANEL_WIDTH, PANEL_HEIGHT, Colors.border);

    renderHeader(state, px, py);

    const content_x = px + 16;
    var content_y = py + 50;

    content_y = renderFormatSection(
        state,
        content_x,
        content_y,
        PANEL_WIDTH - 32,
    );

    content_y += SECTION_GAP;

    content_y = renderDeviceSection(
        state,
        "INPUT DEVICE  (Timecode from turntable)",
        state.enumerator.getCaptureDevices(),
        &state.selected_capture,
        &state.capture_scroll,
        content_x,
        content_y,
        PANEL_WIDTH - 32,
    );

    content_y += SECTION_GAP;

    _ = renderDeviceSection(
        state,
        "OUTPUT DEVICE  (Audio playback)",
        state.enumerator.getPlaybackDevices(),
        &state.selected_playback,
        &state.playback_scroll,
        content_x,
        content_y,
        PANEL_WIDTH - 32,
    );
}

fn renderHeader(state: *SettingsState, px: i32, py: i32) void {
    rl.drawRectangle(px, py, PANEL_WIDTH, 44, Colors.header_bg);
    rl.drawText("Settings", px + 16, py + 12, 22, Colors.title);

    const refresh_x = px + PANEL_WIDTH - 150;
    const refresh_y = py + 10;
    const refresh_w: i32 = 70;
    const refresh_h: i32 = 24;
    const mouse = rl.getMousePosition();
    const mx: i32 = @intFromFloat(mouse.x);
    const my: i32 = @intFromFloat(mouse.y);
    const refresh_hover = mx >= refresh_x and mx < refresh_x + refresh_w and my >= refresh_y and my < refresh_y + refresh_h;

    const rc = if (refresh_hover) Colors.refresh_hover else Colors.refresh_btn;
    rl.drawRectangle(refresh_x, refresh_y, refresh_w, refresh_h, rc);
    rl.drawText("Refresh", refresh_x + 8, refresh_y + 5, 14, rl.Color.init(255, 255, 255, 255));

    if (refresh_hover and rl.isMouseButtonPressed(.left)) {
        state.refreshDevices();
    }

    const close_x = px + PANEL_WIDTH - 64;
    const close_y = py + 10;
    const close_w: i32 = 50;
    const close_h: i32 = 24;
    const close_hover = mx >= close_x and mx < close_x + close_w and my >= close_y and my < close_y + close_h;

    const cc = if (close_hover) Colors.close_btn_hover else Colors.close_btn;
    rl.drawRectangle(close_x, close_y, close_w, close_h, cc);
    rl.drawText("Close", close_x + 8, close_y + 5, 14, rl.Color.init(255, 255, 255, 255));

    if (close_hover and rl.isMouseButtonPressed(.left)) {
        state.visible = false;
    }
}

fn renderFormatSection(state: *SettingsState, x: i32, y: i32, width: i32) i32 {
    rl.drawText("TIMECODE FORMAT", x, y, 14, Colors.section_title);
    const list_y = y + 22;

    const formats = &dvs.formats.builtin_formats;
    const count: i32 = @intCast(formats.len);
    const list_height = count * ROW_HEIGHT;

    rl.drawRectangle(x, list_y, width, list_height, Colors.row_even);
    rl.drawRectangleLines(x, list_y, width, list_height, Colors.border);

    const mouse = rl.getMousePosition();
    const mx: i32 = @intFromFloat(mouse.x);
    const my: i32 = @intFromFloat(mouse.y);

    for (0..@intCast(count)) |fi| {
        const row_y = list_y + @as(i32, @intCast(fi)) * ROW_HEIGHT;
        const is_selected = state.selected_format == fi;
        const is_hovered = mx >= x and mx < x + width and my >= row_y and my < row_y + ROW_HEIGHT;

        const row_color = if (is_selected)
            Colors.row_selected
        else if (is_hovered)
            Colors.row_hover
        else if (fi % 2 == 0)
            Colors.row_even
        else
            Colors.row_odd;

        rl.drawRectangle(x + 1, row_y, width - 2, ROW_HEIGHT, row_color);

        if (is_hovered and rl.isMouseButtonPressed(.left)) {
            state.selected_format = fi;
        }

        const fmt = formats[fi];
        rl.drawText(fmt.desc, x + 8, row_y + 6, 13, Colors.label);

        var detail_buf: [64]u8 = undefined;
        const detail = std.fmt.bufPrintZ(
            &detail_buf,
            "{d}Hz  {d}-bit",
            .{ @as(i32, @intFromFloat(fmt.resolution)), fmt.bits },
        ) catch "";
        rl.drawText(detail, x + width - 140, row_y + 7, 12, rl.Color.init(120, 120, 150, 255));

        if (is_selected) {
            rl.drawRectangle(x + 1, row_y, 3, ROW_HEIGHT, Colors.title);
        }
    }

    return list_y + list_height + 4;
}

fn renderDeviceSection(
    state: *SettingsState,
    title_text: [:0]const u8,
    devices: []const device_mod.DeviceInfo,
    selected: *?usize,
    scroll: *i32,
    x: i32,
    y: i32,
    width: i32,
) i32 {
    _ = state;

    rl.drawText(title_text, x, y, 14, Colors.section_title);
    const list_y = y + 22;

    if (devices.len == 0) {
        rl.drawText("No devices found", x + 8, list_y + 6, 13, Colors.label);
        return list_y + ROW_HEIGHT + 4;
    }

    const visible_count: i32 = @intCast(@min(devices.len, MAX_VISIBLE_ROWS));
    const list_height = visible_count * ROW_HEIGHT;
    const max_scroll: i32 = @max(0, @as(i32, @intCast(devices.len)) - visible_count);

    const mouse = rl.getMousePosition();
    const mx: i32 = @intFromFloat(mouse.x);
    const my: i32 = @intFromFloat(mouse.y);
    const mouse_in_list = mx >= x and mx < x + width and my >= list_y and my < list_y + list_height;

    if (mouse_in_list) {
        const wheel = rl.getMouseWheelMove();
        if (wheel > 0 and scroll.* > 0) scroll.* -= 1;
        if (wheel < 0 and scroll.* < max_scroll) scroll.* += 1;
    }

    rl.drawRectangle(x, list_y, width, list_height, Colors.row_even);
    rl.drawRectangleLines(x, list_y, width, list_height, Colors.border);

    for (0..@intCast(visible_count)) |vi| {
        const di = @as(usize, @intCast(scroll.*)) + vi;
        if (di >= devices.len) break;

        const row_y = list_y + @as(i32, @intCast(vi)) * ROW_HEIGHT;
        const is_selected = selected.* != null and selected.*.? == di;
        const is_hovered = mx >= x and mx < x + width and my >= row_y and my < row_y + ROW_HEIGHT;

        const row_color = if (is_selected)
            Colors.row_selected
        else if (is_hovered)
            Colors.row_hover
        else if (vi % 2 == 0)
            Colors.row_even
        else
            Colors.row_odd;

        rl.drawRectangle(x + 1, row_y, width - 2, ROW_HEIGHT, row_color);

        if (is_hovered and rl.isMouseButtonPressed(.left)) {
            selected.* = di;
        }

        const dev = &devices[di];
        const name = dev.getName();
        rl.drawText(name, x + 8, row_y + 6, 13, Colors.label);

        if (dev.is_default) {
            rl.drawText("[default]", x + width - 80, row_y + 6, 12, Colors.label_default);
        }

        if (is_selected) {
            rl.drawRectangle(x + 1, row_y, 3, ROW_HEIGHT, Colors.title);
        }
    }

    if (devices.len > MAX_VISIBLE_ROWS) {
        renderScrollbar(x + width - 8, list_y, 6, list_height, scroll.*, max_scroll, @intCast(devices.len));
    }

    return list_y + list_height + 4;
}

fn renderScrollbar(x: i32, y: i32, width: i32, height: i32, scroll_pos: i32, max_scroll: i32, total_items: i32) void {
    rl.drawRectangle(x, y, width, height, rl.Color.init(50, 50, 65, 255));

    if (max_scroll <= 0) return;

    const thumb_h: i32 = @max(20, @divTrunc(height * height, total_items * ROW_HEIGHT));
    const track_range = height - thumb_h;
    const thumb_y = y + @divTrunc(track_range * scroll_pos, max_scroll);

    rl.drawRectangle(x, thumb_y, width, thumb_h, rl.Color.init(100, 100, 130, 255));
}
