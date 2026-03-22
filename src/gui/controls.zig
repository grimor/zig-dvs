const std = @import("std");
const rl = @import("raylib");
const app = @import("app.zig");

/// Handle keyboard and mouse input for the application.
pub fn handleInput(state: *app.AppState) void {
    if (state.show_file_prompt) {
        if (rl.isKeyPressed(.escape)) {
            state.closeFilePrompt();
        }
        return;
    }

    if (rl.isKeyPressed(.s) and !state.show_file_prompt) {
        state.settings.toggle();
        return;
    }

    if (rl.isKeyPressed(.escape) and state.settings.visible) {
        state.settings.visible = false;
        return;
    }

    if (state.settings.visible) return;

    if (rl.isKeyPressed(.one)) {
        state.active_deck = 0;
    }
    if (rl.isKeyPressed(.two)) {
        state.active_deck = 1;
    }

    if (rl.isKeyPressed(.space)) {
        state.decks[state.active_deck].togglePlay();
    }

    if (rl.isKeyPressed(.l)) {
        state.openFilePrompt(state.active_deck);
    }

    if (rl.isKeyPressed(.d)) {
        state.decks[state.active_deck].toggleDebug();
    }
}
