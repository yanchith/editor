Input :: struct {
    data_path:   string;
    log_path:    string;
    config_path: string;

    quit: bool;
    
    time:  Apollo_Time; // Starts at 0.
    dtime: Apollo_Time;

    time_of_program_start: Apollo_Time; // To convert time from platform.get_current_time_monotonic such that it starts at 0.

    // When adding stuff here, see :BatterySaver.

    frame_requested_by_editor: bool;

    monitor_refresh_rate: s64; // 30, 60, 69, 120, 240, 420

    window_size: IVector2;
    window_scale_factor: f32;

    // Mouse position and wheel are already integrated by the OS or the input layer. Maybe we could
    // try and get to the raw events and integrate it ourselves, so that we can know where the mouse
    // was between keystrokes on the same frame, but it doesn't seem to be that useful.
    mouse_position:    Vector2;
    mouse_wheel_delta: s64;

    watched_directory_changes: [] Watched_Directory_Change; // Call platform.watch_directory() to get these.
    events: [] Input_Event;

    previous_frame_profile_time_scale: f64;
    previous_frame_profile_zones: [] Profiler_Zone;
    previous_frame_profile_zone_labels: [] string;
}

Watched_Directory_Change :: struct {
    path: string;
    flags: Flags;

    Flags :: enum_flags u64 {
        NONE :: 0;

        ADDED              :: 0x01;
        REMOVED            :: 0x02;
        MODIFIED           :: 0x04;
        ATTRIBUTES_CHANGED :: 0x08;

        MOVED      :: 0x10;
        MOVED_FROM :: 0x20; // Move event is for the old path.
        MOVED_TO   :: 0x40; // Move event is for the new path.

        // A file in this directory changed without the watcher catching the change. This can be an
        // OS limitation, or because the buffer with our watched events overflowed.
        NEED_FULL_CHILDREN_SCAN :: 0x0100;
    }
}

#assert size_of(Input_Event) == 12;
Input_Event :: struct  {
    type: Type;
    flags: Flags;

    // We previously tracked modifiers ourselves, by processing input events and looking for modifier keys being
    // pressed and released. However, at least on macOS, this is impossible (?) to do correctly.
    //
    // This is because cmd+tab, cmd+` or other hotkeys that defocus the application cause the release event
    // to never arrive, so the application will think that e.g. the cmd key is always pressed,
    // until it sees a release event for that key.
    //
    // On Windows, the previous approach worked better, but even there it is probably safer to query the OS for
    // the actual state of the key (modules/Input does that).
    modifiers: Modifier_Flags;

    data: u32;
    data_without_shift: u32;

    // Overlays instead of tagged union for more control over data data layout.
    #overlay (data) key: Key;
    #overlay (data) codepoint: Codepoint;
    
    #overlay (data_without_shift) codepoint_without_shift: Codepoint;

    Type :: enum u16 {
        KEY       :: 0;
        CODEPOINT :: 1;
    }

    Flags :: enum_flags u8 {
        NONE :: 0;

        PRESSED :: 0x01; // Whether the key is right now pressed. Absence of this flag means released.
        REPEAT  :: 0x02; // Whether the key is a synthetic OS repeat event. We currently don't use this?
    }
}

// u8, so that it fits in Input_Event.
Modifier_Flags :: enum_flags u8 {
    NONE :: 0;

    CTRL  :: 0x01;
    ALT   :: 0x02;
    SHIFT :: 0x04;
    META  :: 0x08;
}

KEY_COUNT :: #run enum_highest_value(Key) + 1;
Key :: enum u32 {
    CTRL;
    ALT;
    SHIFT;
    META;

    ARROW_UP;
    ARROW_DOWN;
    ARROW_LEFT;
    ARROW_RIGHT;

    PAGE_UP;
    PAGE_DOWN;

    HOME;
    END;

    INSERT;
    // DELETE is a codepoint.

    F1;
    F2;
    F3;
    F4;
    F5;
    F6;
    F7;
    F8;
    F9;
    F10;
    F11;
    F12;

    PRINT_SCREEN;

    MB_LEFT;
    MB_RIGHT;
    MB_MIDDLE;
}

// A unicode codepoint.
Codepoint :: enum u32 {
    NULL :: 0;

    BACKSPACE   :: 8;
    TAB         :: 9;
    LINEFEED    :: 10; // We get this e.g. when we Ctrl+Enter on Windows
    ENTER       :: 13;
    ESCAPE      :: 27;
    SPACEBAR    :: 32;

    // The visible characters live in the interval [33, 126] and have their usual ascii values.

    DELETE :: 127;
}

Input_State :: struct {
    // TODO(jt): @Cleanup We are already selectively copying things from Input here. Consider
    // copying the whole input here, so any function that has access to editor also has access to
    // this frame's input, and we don't have to pass it manually.
    time: Apollo_Time;

    window_size: IVector2;
    window_scale_factor: f32;

    mouse_position: Vector2;

    mb_left_last_press: Apollo_Time;
    mb_left_multiclicks: s64;

    keys: [KEY_COUNT] Key_State;
    modifiers: Modifier_Flags; // Modifier state as of last event. See Event.modifiers.
}

Key_State :: enum_flags u8 {
    NONE     :: 0;

    DOWN     :: 0x01;
    PRESSED  :: 0x02;
    RELEASED :: 0x04;
}

input_state_update_on_frame_start :: (input_state: *Input_State, input: Input) {
    MULTICLICK_ABORT_DISTANCE :: 1.0;
    
    if length(input_state.mouse_position - input.mouse_position) > MULTICLICK_ABORT_DISTANCE * input.window_scale_factor {
        input_state.mb_left_multiclicks = 0;
    }

    if input.time - input_state.mb_left_last_press > MULTICLICK_PERIOD {
        input_state.mb_left_multiclicks = 0;
    }

    for * input_state.keys {
        it.* &= ~(.PRESSED | .RELEASED);
    }

    input_state.time = input.time;

    input_state.window_size = input.window_size;
    input_state.window_scale_factor = input.window_scale_factor;

    input_state.mouse_position = input.mouse_position;
}

input_state_update_with_event :: (input_state: *Input_State, event: Input_Event) {
    if event.type == .KEY {
        key := event.key;

        if event.flags & .PRESSED {
            input_state.keys[key] |= .DOWN | .PRESSED;

            if key == .MB_LEFT {
                input_state.mb_left_last_press = input_state.time;
                input_state.mb_left_multiclicks += 1;
            }
        } else {
            // Do not clear PRESSED. So that we can detect single-frame press and release.
            input_state.keys[key] &= ~.DOWN;
            input_state.keys[key] |= .RELEASED;
        }
    }

    input_state.modifiers = event.modifiers;
}
