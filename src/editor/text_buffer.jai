Text_Buffer :: struct {
    // TODO(jt): @Cleanup Key_Map, inspired by Bucket_Array gives you a way to easily set the
    // allocator in one place, so you can declare on stack and set the allocator, like you are used
    // to with regular arrays:
    //
    // key_map: Key_Map;
    // key_map.allocator = arena_allocator(editor.perm_arena);
    // key_map_init(*key_map, 128);
    //
    // Let's think of a way of doing this with Text_Buffer and its two arenas. The problem here is
    // the amount of entry points, but maybe that can be thought through?

    arena: *Arena;
    arena_mark: Arena_Mark;

    // This arena stores the actual edit texts. This way, we can pop/decommit when we discard unapplied edits.
    edit_text_arena: *Arena;
    edit_text_arena_mark: Arena_Mark;

    gb: Gap_Buffer;

    // SoA version of a line struct:
    //
    // Line :: struct {
    //    char_count: s64; // Including newline at the end
    //    byte_count: s64;
    // }
    //
    line_bytes: [..] s64; // Always at least one. :NeedsInit
    line_chars: [..] s64; // Always at least one. :NeedsInit
    line_count: s64;

    // TODO(jt): @Memory A slight improvement on having edit texts in a separate arena is also
    // having the edits there as a linked list. When we discard_unapplied_edits, we can also fully
    // nuke the edit metadata. This will leave just gap_buffer, line_bytes, line_chars and chunks.gb_indices
    // sharing the main arena.
    //
    // UPDATE: after editing a (less than 1000 lines) file for the whole day,
    // the buffer arena claimed up to 5MB. Probably need to do something about it long term.
    edits: [..] Edit;
    // Undoing decreases this. Redoing increases. When editing, this is the same as edits.count,
    // because edits that were undone are discarded.
    applied_edit_count: s64;

    binary_mode: bool;

    // Chunks is a cache of gap buffer indices per a chunk of lines. It is here so text_buffer_get_gap_buffer_index_for_line/location
    // doesn't have to count up the byte index from the start of the document, only from last chunk. Edits invalidate the cache below
    // the edit, and getting a gap buffer index reconstructs it. Doing this means we traverse (parts of) the document ~once per edit,
    // instead of many times per frame. With the cache we can navigate around and perform simple edits for large documents (> 1GB)
    // without dropping frames.
    //
    // The chunk cache is behind a pointer, so that we can modify it even if the caller doesn't give us a pointer to the text buffer.
    // This was to prevent changing all the callsites after introducing the cache, but maybe we should have been honest
    // about mutation. We can still do this.
    //
    // Lastly, I want to say I hate everything about this. The text buffer is far from simple at this point,
    // and introducing another layer of caching is the last thing I wanted to do, but the speed gains are real.
    // We could perhaps simplify by invalidating *all* chunks for every edit, so invalidation code doesn't need to be so careful.
    //
    //   -jt, 3 September 2026
    chunks: *Chunks; // Must be allocated. :NeedsInit

    Chunks :: struct {
        gb_indices: [..] s64;          // Always at least one. :NeedsInit
        gb_indices_highest_valid: s64; // This is always at least 0, and 0th chunk is always valid, because the gb index is always 0.
    }

    // This is now much we have to count manually when getting the gap buffer index,
    // but it also means less memory used by the cache.
    CHUNK_LINES_LOG2 :: 10;
    CHUNK_LINES      :: 1 << CHUNK_LINES_LOG2;
}

Text_Cursors :: struct {
    c0: Text_Location;
    c1: Text_Location;
    x0_explicit: s64;
}

text_cursors_join :: inline (cursors: *Text_Cursors) {
    cursors.c1 = cursors.c0;
}

text_cursors_horizontal_move_was_explicit :: inline (cursors: *Text_Cursors) {
    cursors.x0_explicit = cursors.c0.x;
}

Text_Location :: struct {
    x: s64;
    y: s64;
}

operator == :: (a: Text_Location, b: Text_Location) -> bool {
    return a.x == b.x && a.y == b.y;
}

text_location_sort :: (loc0: *Text_Location, loc1: *Text_Location) {
    if loc0.y > loc1.y {
        swap(loc0, loc1);
    } else if loc0.y == loc1.y && loc0.x > loc1.x {
        swap(loc0, loc1);
    }
}

text_location_min :: (a: Text_Location, b: Text_Location) -> Text_Location {
    if a.y < b.y {
        return a;
    } else if a.y > b.y {
        return b;
    } else if a.x < b.x {
        return a;
    } else {
        return b;
    }
}

text_location_max :: (a: Text_Location, b: Text_Location) -> Text_Location {
    if a.y < b.y {
        return b;
    } else if a.y > b.y {
        return a;
    } else if a.x < b.x {
        return b;
    } else {
        return a;
    }
}

Edit :: struct {
    type:  Type;
    flags: Flags;

    text: string;
    text_mark := Arena_Mark.{ -1 }; // Marks the restore point after the text of this edit has been inserted.

    // Nonzero, if this is INSERT_MEMSET, in which case use this and ignore text and text_mark.
    memset_value: u8;
    memset_count: s64;

    gb_index_before: s64;
    gb_index_after:  s64;

    // The actual position of the cursor0 before and after the edit took place. Cursor1 is not
    // saved, because we don't need it for edits. (It is saved for display.)
    cursor0_for_edit_before: Text_Location;
    cursor0_for_edit_after:  Text_Location;

    // The positions for human display. Quite often, these are the same as the cursors for editing,
    // but some operations move the cursors before and after doing the actual edit.
    cursor0_for_display_before: Text_Location;
    cursor0_for_display_after:  Text_Location;
    cursor1_for_display_before: Text_Location;
    cursor1_for_display_after:  Text_Location;

    Type :: enum u32 {
        INSERT_FORWARD;
        INSERT_FORWARD_MEMSET;
        // INSERT_BACKWARD does not exist as a human-triggered action, but the undo system supports
        // it to undo DELETE_BACKWARD.

        DELETE_FORWARD;
        DELETE_BACKWARD;
        DELETE_BACKWARD_MEMSET;
    }

    Flags :: enum_flags u32 {
        NONE :: 0;

        FUSED_WITH_PREVIOUS :: 0x01; // When applying/undoing, also apply previous edit.
        FUSED_WITH_NEXT     :: 0x02; // When applying/redoing, also apply next edit.
    }
}

Undo_Modifier :: enum {
    NONE;
    FUSE;    // Logically fuse this edit with the previous one in the edit history, such that they can not be undone/redone independently.
    OMIT;    // Do not record history for this edit. This is only valid before there are any recorded edits.

    CAN_AUTOFUSE; // Think about applying FUSE, then maybe do it.
}

// :NeedsInit
//
// text_buffer_init has to be called, or someone must do its equivalent: create the first line
// and allocate the chunks internal pointer.
//
// The two arenas can either be the same (easier to setup), or two distinct dedicated arenas (allows
// memory in the edit_text_arena to be reclaimed for changes that are no longer used). Text_Buffer
// preserves allocations already present in these arenas, but you should not use them after they
// have been passed in here. We might redesign this.
text_buffer_init :: (buffer: *Text_Buffer, arena: *Arena, edit_text_arena: *Arena = null) {
    buffer.* = {};

    buffer.arena = arena;
    buffer.arena_mark = arena_get_mark(arena);

    if edit_text_arena {
        buffer.edit_text_arena = edit_text_arena;
        buffer.edit_text_arena_mark = arena_get_mark(edit_text_arena);
    } else {
        buffer.edit_text_arena = buffer.arena;
        buffer.edit_text_arena_mark = buffer.arena_mark;
    }

    buffer.gb.allocator = arena_allocator(arena);

    buffer.line_bytes.allocator = arena_allocator(arena);
    buffer.line_chars.allocator = arena_allocator(arena);
    buffer.line_count = 0;

    buffer.edits.allocator = arena_allocator(arena);
    buffer.applied_edit_count = 0;

    // :NeedsInit
    buffer.chunks = arena_push(arena, Text_Buffer.Chunks);
    buffer.chunks.gb_indices.allocator = arena_allocator(arena);
    array_add(*buffer.chunks.gb_indices);
    buffer.chunks.gb_indices_highest_valid = 0;

    add_line(buffer); // :NeedsInit

    assert_valid_buffer(buffer);
}

// Note that if you have cursors, you have to zero them yourself.
text_buffer_reset :: (buffer: *Text_Buffer) {
    assert_valid_buffer(buffer);

    gap_buffer_reset(*buffer.gb);

    array_reset(*buffer.line_bytes);
    array_reset(*buffer.line_chars);
    buffer.line_count = 0;

    array_reset(*buffer.edits);
    buffer.applied_edit_count = 0;

    buffer.binary_mode = false;

    arena_pop_to_mark(buffer.arena, buffer.arena_mark);
    arena_pop_to_mark(buffer.edit_text_arena, buffer.edit_text_arena_mark);

    // :NeedsInit
    buffer.chunks = arena_push(buffer.arena, Text_Buffer.Chunks);
    buffer.chunks.gb_indices.allocator = arena_allocator(buffer.arena);
    array_add(*buffer.chunks.gb_indices);
    buffer.chunks.gb_indices_highest_valid = 0;

    add_line(buffer); // :NeedsInit

    assert_valid_buffer(buffer);
}

text_buffer_append :: (buffer: *Text_Buffer, text: string) {
    assert(buffer.edits.count == 0, "Can only append to buffers without recorded changes");

    end      := text_buffer_get_end(buffer);
    gb_index := text_buffer_get_gap_buffer_index_for_location(buffer, end);

    gap_buffer_move_gap_to(*buffer.gb, gb_index);
    gap_buffer_insert(*buffer.gb, text);

    // TODO(jt): @Cleanup @Hack We are making fake cursors here, because the update needs it. Maybe we should rethink that?
    cursors := Text_Cursors.{ end, end, end.x };
    update_index_for_insert(buffer, *cursors, text);

    // Nothing to invalidate, because we are appending where the chunks don't exist yet.

    assert_valid_buffer(buffer);
}

text_buffer_insert_ascii :: (buffer: *Text_Buffer, cursors: *Text_Cursors, ascii: u8, count: s64, undo_modifier := Undo_Modifier.NONE) -> changed: bool {
    ProfileZone("text_buffer_insert_ascii");

    assert_valid(buffer, cursors);

    if undo_modifier == .OMIT {
        assert(buffer.edits.count == 0, "Omitting edits from history is only allowed before any edits are recorded.");
    }

    insert_caused_delete_selection := false;

    if cursors.c0 != cursors.c1 {
        text_buffer_delete_selection(buffer, cursors, undo_modifier);
        assert(cursors.c0 == cursors.c1);

        insert_caused_delete_selection = true;

        // Fallthrough!
    }

    if count == 0 {
        return insert_caused_delete_selection;
    }

    line_to_invalidate := cursors.c0.y;

    gb_index := text_buffer_get_gap_buffer_index_for_location(buffer, cursors.c0);
    gap_buffer_move_gap_to(*buffer.gb, gb_index);
    gap_buffer_insert(*buffer.gb, ascii, count);

    edit: *Edit;
    if undo_modifier != .OMIT {
        discard_unapplied_edits(buffer);

        edit = array_add(*buffer.edits);
        edit.type = .INSERT_FORWARD_MEMSET;
        edit.memset_value = ascii;
        edit.memset_count = count;
        edit.gb_index_before = gb_index;
        edit.gb_index_after = gb_index + count; sanity_assert(edit.gb_index_after == buffer.gb.gap_index);
        // The after cursors are set, well after.
        edit.cursor0_for_edit_before = cursors.c0;
        edit.cursor0_for_display_before = cursors.c0;
        edit.cursor1_for_display_before = cursors.c1;

        if insert_caused_delete_selection {
            // insert_caused_delete_selection *should* always mean the there is already something in
            // the undo buffer, hence the assert.
            assert(buffer.edits.count > 1);
            maybe_fuse_last_edits(buffer.edits);
        } else if undo_modifier == .FUSE {
            maybe_fuse_last_edits(buffer.edits);
        } else if undo_modifier == .CAN_AUTOFUSE {
            maybe_fuse_last_edits(buffer.edits, is_autofuse = true);
        }

        buffer.applied_edit_count = buffer.edits.count;
    }

    update_index_for_insert(buffer, cursors, ascii, count);

    if undo_modifier != .OMIT {
        edit.cursor0_for_edit_after = cursors.c0;
        edit.cursor0_for_display_after = cursors.c0;
        edit.cursor1_for_display_after = cursors.c0;
    }

    text_cursors_join(cursors);
    text_cursors_horizontal_move_was_explicit(cursors);

    invalidate_chunk_for_line(buffer, line_to_invalidate);

    assert_valid(buffer, cursors);

    return true;
}

text_buffer_insert_char :: (buffer: *Text_Buffer, cursors: *Text_Cursors, char: u32, undo_modifier := Undo_Modifier.NONE) -> changed: bool {
    buf: [4] u8;
    s: string;
    s.data = buf.data;
    Unicode.character_utf32_to_utf8(char, *s);

    return /*inline?*/ text_buffer_insert(buffer, cursors, s, undo_modifier);
}

text_buffer_insert :: (buffer: *Text_Buffer, cursors: *Text_Cursors, bytes: [] u8, undo_modifier := Undo_Modifier.NONE) -> changed: bool {
    /*inline?*/ return text_buffer_insert(buffer, cursors, cast(string, bytes), undo_modifier);
}

text_buffer_insert :: (buffer: *Text_Buffer, cursors: *Text_Cursors, text: string, undo_modifier := Undo_Modifier.NONE) -> changed: bool {
    ProfileZone("text_buffer_insert");

    assert_valid(buffer, cursors);

    if undo_modifier == .OMIT {
        assert(buffer.edits.count == 0, "Omitting edits from history is only allowed before any edits are recorded.");
    }

    insert_caused_delete_selection := false;

    if cursors.c0 != cursors.c1 {
        text_buffer_delete_selection(buffer, cursors, undo_modifier);
        assert(cursors.c0 == cursors.c1);

        insert_caused_delete_selection = true;

        // Fallthrough!
    }

    // Early exit is below delete_selection, so that the selection is always deleted, even if we have nothing to insert.
    // Example uses are search&replace with empty string (or pasting an empty clipboard?).
    if text.count == 0 {
        return insert_caused_delete_selection;
    }

    line_to_invalidate := cursors.c0.y;

    gb_index := text_buffer_get_gap_buffer_index_for_location(buffer, cursors.c0);
    gap_buffer_move_gap_to(*buffer.gb, gb_index);
    gap_buffer_insert(*buffer.gb, text);

    edit: *Edit;
    if undo_modifier != .OMIT {
        discard_unapplied_edits(buffer);

        edit = array_add(*buffer.edits);
        edit.type = .INSERT_FORWARD;
        edit.text = arena_push_string(buffer.edit_text_arena, text);
        edit.text_mark = arena_get_mark(buffer.edit_text_arena);
        edit.gb_index_before = gb_index;
        edit.gb_index_after = gb_index + text.count; sanity_assert(edit.gb_index_after == buffer.gb.gap_index);
        // The after cursors are set, well after.
        edit.cursor0_for_edit_before = cursors.c0;
        edit.cursor0_for_display_before = cursors.c0;
        edit.cursor1_for_display_before = cursors.c1;

        if insert_caused_delete_selection {
            // insert_caused_delete_selection *should* always mean the there is already something in
            // the undo buffer, hence the assert.
            assert(buffer.edits.count > 1);
            maybe_fuse_last_edits(buffer.edits);
        } else if undo_modifier == .FUSE {
            maybe_fuse_last_edits(buffer.edits);
        } else if undo_modifier == .CAN_AUTOFUSE {
            maybe_fuse_last_edits(buffer.edits, is_autofuse = true);
        }

        buffer.applied_edit_count = buffer.edits.count;
    }

    update_index_for_insert(buffer, cursors, text);

    if undo_modifier != .OMIT {
        edit.cursor0_for_edit_after = cursors.c0;
        edit.cursor0_for_display_after = cursors.c0;
        edit.cursor1_for_display_after = cursors.c0;
    }

    text_cursors_join(cursors);
    text_cursors_horizontal_move_was_explicit(cursors);

    invalidate_chunk_for_line(buffer, line_to_invalidate);

    assert_valid(buffer, cursors);

    return true;
}

text_buffer_delete_all :: (buffer: *Text_Buffer, cursors: *Text_Cursors) -> /* Pointing to the internal gap buffer */ string {
    start := text_buffer_get_start(buffer);
    end   := text_buffer_get_end(buffer);

    c: Text_Cursors = { start, end, start.x };

    view := /*inline?*/ text_buffer_delete_selection(buffer, *c);

    cursors.* = {};

    return view;
}

text_buffer_delete_selection :: (buffer: *Text_Buffer, cursors: *Text_Cursors, undo_modifier := Undo_Modifier.NONE) -> /* Pointing to the internal gap buffer */ string {
    ProfileZone("text_buffer_delete_selection");

    assert_valid(buffer, cursors);

    if undo_modifier == .OMIT {
        assert(buffer.edits.count == 0, "Omitting edits from history is only allowed before any edits are recorded.");
    }

    _start := cursors.c0;
    _end   := cursors.c1;

    if _start == _end {
        return "";
    }

    start := _start;
    end   := _end;
    text_location_sort(*start, *end);

    line_to_invalidate := start.y;

    start_gb_index := text_buffer_get_gap_buffer_index_for_location(buffer, start);
    end_gb_index   := text_buffer_get_gap_buffer_index_for_location(buffer, end);
    delete_count := end_gb_index - start_gb_index;

    gap_buffer_move_gap_to(*buffer.gb, start_gb_index);
    deleted_bytes := gap_buffer_delete_forward(*buffer.gb, delete_count);
    deleted       := cast(string, deleted_bytes);

    sanity_assert(deleted_bytes.count == delete_count);

    cursors.c0 = start;
    cursors.c1 = start;

    if undo_modifier != .OMIT {
        discard_unapplied_edits(buffer);

        edit := array_add(*buffer.edits);
        edit.type = .DELETE_FORWARD;
        edit.text = arena_push_string(buffer.edit_text_arena, deleted);
        edit.text_mark = arena_get_mark(buffer.edit_text_arena);
        edit.gb_index_before = start_gb_index;
        edit.gb_index_after = start_gb_index; sanity_assert(edit.gb_index_after == buffer.gb.gap_index);
        // We give the sorted start cursor for edit, and the unsorted cursors for display.
        edit.cursor0_for_edit_before = start;
        edit.cursor0_for_edit_after = start;
        edit.cursor0_for_display_before = _start;
        edit.cursor0_for_display_after = start;
        edit.cursor1_for_display_before = _end;
        edit.cursor1_for_display_after = start;

        if undo_modifier == .FUSE {
            maybe_fuse_last_edits(buffer.edits);
        } else if undo_modifier == .CAN_AUTOFUSE {
            maybe_fuse_last_edits(buffer.edits, is_autofuse = true);
        }
    }

    buffer.applied_edit_count = buffer.edits.count;

    update_index_for_delete_forward(buffer, cursors, deleted);

    text_cursors_horizontal_move_was_explicit(cursors);

    invalidate_chunk_for_line(buffer, line_to_invalidate);

    assert_valid(buffer, cursors);

    return deleted;
}

text_buffer_delete_forward :: (buffer: *Text_Buffer, cursors: *Text_Cursors, char_count: s64, undo_modifier := Undo_Modifier.NONE) -> /* Pointing to the internal gap buffer */ string {
    ProfileZone("text_buffer_delete_forward");

    assert_valid(buffer, cursors);

    if undo_modifier == .OMIT {
        assert(buffer.edits.count == 0, "Omitting edits from history is only allowed before any edits are recorded.");
    }

    if cursors.c0 != cursors.c1 {
        deleted := text_buffer_delete_selection(buffer, cursors, undo_modifier);
        assert(cursors.c0 == cursors.c1);

        return deleted;
    }

    if char_count <= 0 {
        return "";
    }

    gb_index := text_buffer_get_gap_buffer_index_for_location(buffer, cursors.c0);
    gap_buffer_move_gap_to(*buffer.gb, gb_index);

    text := cast(string, gap_buffer_get_bytes_after_gap(buffer.gb));
    if text.count == 0 {
        return "";
    }

    line_to_invalidate := cursors.c0.y;

    deleted_byte_count := 0;
    while char_count && text.count {
        if text[0] == "\n" {
            assert(cursors.c0.y < buffer.line_bytes.count - 1);          // The last line can't have a newline.
            assert(cursors.c0.x == buffer.line_chars[cursors.c0.y] - 1); // The newline has to be the last char.

            buffer.line_chars[cursors.c0.y] -= 1;
            buffer.line_bytes[cursors.c0.y] -= 1;

            buffer.line_chars[cursors.c0.y] += buffer.line_chars[cursors.c0.y + 1];
            buffer.line_bytes[cursors.c0.y] += buffer.line_bytes[cursors.c0.y + 1];

            // TODO(jt): @Speed If this becomes a speed problem, try doing remove_lines, like update_index_for_delete_forward does.
            remove_line(buffer, cursors.c0.y + 1);

            advance(*text);
            assert(text.count >= 0);

            char_count         -= 1;
            deleted_byte_count += 1;
        } else {
            codepoint_advance: s64 = 1;
            if !buffer.binary_mode {
                _, codepoint_advance = find_next_utf8_char_boundary(text, 0);
            }

            buffer.line_chars[cursors.c0.y] -= 1;
            buffer.line_bytes[cursors.c0.y] -= codepoint_advance;

            advance(*text, codepoint_advance);
            assert(text.count >= 0);

            char_count         -= 1;
            deleted_byte_count += codepoint_advance;
        }
    }

    deleted := cast(string, gap_buffer_delete_forward(*buffer.gb, deleted_byte_count));

    if undo_modifier != .OMIT {
        discard_unapplied_edits(buffer);

        edit := array_add(*buffer.edits);
        edit.type = .DELETE_FORWARD;
        edit.text = arena_push_string(buffer.edit_text_arena, deleted);
        edit.text_mark = arena_get_mark(buffer.edit_text_arena);
        edit.gb_index_before = gb_index;
        edit.gb_index_after = gb_index; sanity_assert(edit.gb_index_after == buffer.gb.gap_index);
        edit.cursor0_for_edit_before = cursors.c0;
        edit.cursor0_for_edit_after = cursors.c0;
        edit.cursor0_for_display_before = cursors.c0;
        edit.cursor0_for_display_after = cursors.c0;
        edit.cursor1_for_display_before = cursors.c0;
        edit.cursor1_for_display_after = cursors.c0;

        if undo_modifier == .FUSE {
            maybe_fuse_last_edits(buffer.edits);
        } else if undo_modifier == .CAN_AUTOFUSE {
            maybe_fuse_last_edits(buffer.edits, is_autofuse = true);
        }

        buffer.applied_edit_count = buffer.edits.count;
    }

    text_cursors_join(cursors);
    text_cursors_horizontal_move_was_explicit(cursors);

    invalidate_chunk_for_line(buffer, line_to_invalidate);

    assert_valid(buffer, cursors);

    return deleted;
}

text_buffer_delete_backward :: (buffer: *Text_Buffer, cursors: *Text_Cursors, char_count: s64, undo_modifier := Undo_Modifier.NONE) -> /* Pointing to the internal gap buffer */ string {
    ProfileZone("text_buffer_delete_backward");

    assert_valid(buffer, cursors);

    if undo_modifier == .OMIT {
        assert(buffer.edits.count == 0, "Omitting edits from history is only allowed before any edits are recorded.");
    }

    if cursors.c0 != cursors.c1 {
        deleted := text_buffer_delete_selection(buffer, cursors);
        assert(cursors.c0 == cursors.c1);

        return deleted;
    }

    if char_count <= 0 {
        return "";
    }

    gb_index := text_buffer_get_gap_buffer_index_for_location(buffer, cursors.c0);
    gap_buffer_move_gap_to(*buffer.gb, gb_index);

    text := cast(string, gap_buffer_get_bytes_before_gap(buffer.gb));
    if text.count == 0 {
        return "";
    }

    line_to_invalidate := max(cursors.c0.y - 1, 0);

    old_cursor := cursors.c0;

    deleted_byte_count := 0;
    while char_count && text.count {
        if text[text.count - 1] == "\n" {
            assert(cursors.c0.x == 0);
            assert(cursors.c0.y > 0);

            new_cursor_x := buffer.line_chars[cursors.c0.y - 1] - 1;

            buffer.line_chars[cursors.c0.y - 1] -= 1;
            buffer.line_bytes[cursors.c0.y - 1] -= 1;

            buffer.line_chars[cursors.c0.y - 1] += buffer.line_chars[cursors.c0.y];
            buffer.line_bytes[cursors.c0.y - 1] += buffer.line_bytes[cursors.c0.y];

            // TODO(jt): @Speed If this becomes a speed problem (after we can delete multiple characters), try doing remove_lines, like update_index_for_delete_forward does.
            remove_line(buffer, cursors.c0.y);

            cursors.c0.x = new_cursor_x;
            cursors.c0.y -= 1;

            text.count -= 1;
            assert(text.count >= 0);

            char_count         -= 1;
            deleted_byte_count += 1;
        } else {
            codepoint_advance: s64 = 1;
            if !buffer.binary_mode {
                _, codepoint_advance = find_previous_utf8_char_boundary(text, text.count);
            }

            buffer.line_chars[cursors.c0.y] -= 1;
            buffer.line_bytes[cursors.c0.y] -= codepoint_advance;

            cursors.c0.x -= 1;

            text.count -= codepoint_advance;
            assert(text.count >= 0);

            char_count         -= 1;
            deleted_byte_count += codepoint_advance;
        }
    }

    deleted := cast(string, gap_buffer_delete_backward(*buffer.gb, deleted_byte_count));

    if undo_modifier != .OMIT {
        discard_unapplied_edits(buffer);

        edit := array_add(*buffer.edits);
        edit.type = .DELETE_BACKWARD;
        edit.text = arena_push_string(buffer.edit_text_arena, deleted);
        edit.text_mark = arena_get_mark(buffer.edit_text_arena);
        edit.gb_index_before = gb_index;
        edit.gb_index_after = gb_index - deleted.count; sanity_assert(edit.gb_index_after == buffer.gb.gap_index);
        edit.cursor0_for_edit_before = old_cursor;
        edit.cursor0_for_edit_after = cursors.c0;
        edit.cursor0_for_display_before = old_cursor;
        edit.cursor0_for_display_after = cursors.c0;
        edit.cursor1_for_display_before = old_cursor;
        edit.cursor1_for_display_after = cursors.c0;

        if undo_modifier == .FUSE {
            maybe_fuse_last_edits(buffer.edits);
        } else if undo_modifier == .CAN_AUTOFUSE {
            maybe_fuse_last_edits(buffer.edits, is_autofuse = true);
        }

        buffer.applied_edit_count = buffer.edits.count;
    }

    text_cursors_join(cursors);
    text_cursors_horizontal_move_was_explicit(cursors);

    invalidate_chunk_for_line(buffer, line_to_invalidate);

    assert_valid(buffer, cursors);

    return deleted;
}

text_buffer_delete_forward_within :: (buffer: *Text_Buffer, cursors: *Text_Cursors, is_inside: (u32) -> bool) -> /* Pointing to the internal gap buffer */ string {
    ProfileZone("text_buffer_delete_forward_within");

    assert_valid(buffer, cursors);

    search_cursors := cursors.*;
    moved := text_buffer_move_forward_within(buffer, *search_cursors, false, is_inside);
    if !moved {
        return "";
    }

    line_to_invalidate := cursors.c0.y;

    start_gb_index := text_buffer_get_gap_buffer_index_for_location(buffer, cursors.c0);
    end_gb_index   := text_buffer_get_gap_buffer_index_for_location(buffer, search_cursors.c0);
    delete_count := end_gb_index - start_gb_index;

    gap_buffer_move_gap_to(*buffer.gb, start_gb_index);
    deleted_bytes := gap_buffer_delete_forward(*buffer.gb, delete_count);
    deleted       := cast(string, deleted_bytes);

    sanity_assert(deleted_bytes.count == delete_count);

    discard_unapplied_edits(buffer);

    edit := array_add(*buffer.edits);
    edit.type = .DELETE_FORWARD;
    edit.text = arena_push_string(buffer.edit_text_arena, deleted);
    edit.text_mark = arena_get_mark(buffer.edit_text_arena);
    edit.gb_index_before = start_gb_index;
    edit.gb_index_after = start_gb_index; sanity_assert(edit.gb_index_after == buffer.gb.gap_index);
    edit.cursor0_for_edit_before = cursors.c0;
    edit.cursor0_for_edit_after = cursors.c0;
    edit.cursor0_for_display_before = cursors.c0;
    edit.cursor0_for_display_after = cursors.c0;
    edit.cursor1_for_display_before = cursors.c1;
    edit.cursor1_for_display_after = cursors.c0;

    buffer.applied_edit_count = buffer.edits.count;

    update_index_for_delete_forward(buffer, cursors, deleted);

    text_cursors_join(cursors);
    text_cursors_horizontal_move_was_explicit(cursors);

    invalidate_chunk_for_line(buffer, line_to_invalidate);

    assert_valid(buffer, cursors);

    return deleted;
}

text_buffer_delete_backward_within :: (buffer: *Text_Buffer, cursors: *Text_Cursors, is_inside: (u32) -> bool) -> /* Pointing to the internal gap buffer */ string {
    ProfileZone("text_buffer_delete_backward_within");

    assert_valid(buffer, cursors);

    search_cursors := cursors.*;
    moved := text_buffer_move_backward_within(buffer, *search_cursors, false, is_inside);
    if !moved {
        return "";
    }

    line_to_invalidate := search_cursors.c0.y;

    start_gb_index := text_buffer_get_gap_buffer_index_for_location(buffer, search_cursors.c0);
    end_gb_index   := text_buffer_get_gap_buffer_index_for_location(buffer, cursors.c0);
    delete_count := end_gb_index - start_gb_index;

    gap_buffer_move_gap_to(*buffer.gb, start_gb_index);
    deleted_bytes := gap_buffer_delete_forward(*buffer.gb, delete_count);
    deleted       := cast(string, deleted_bytes);

    sanity_assert(deleted_bytes.count == delete_count);

    discard_unapplied_edits(buffer);

    edit := array_add(*buffer.edits);
    edit.type = .DELETE_BACKWARD;
    edit.text = arena_push_string(buffer.edit_text_arena, deleted);
    edit.text_mark = arena_get_mark(buffer.edit_text_arena);
    edit.gb_index_before = end_gb_index;
    edit.gb_index_after = start_gb_index;
    edit.cursor0_for_edit_before = cursors.c0;
    edit.cursor0_for_edit_after = search_cursors.c0;
    edit.cursor0_for_display_before = cursors.c0;
    edit.cursor0_for_display_after = search_cursors.c0;
    edit.cursor1_for_display_before = cursors.c1;
    edit.cursor1_for_display_after = search_cursors.c0;

    buffer.applied_edit_count = buffer.edits.count;

    update_index_for_delete_backward(buffer, cursors, deleted);

    cursors.* = search_cursors;

    text_cursors_join(cursors);
    text_cursors_horizontal_move_was_explicit(cursors);

    invalidate_chunk_for_line(buffer, line_to_invalidate);

    assert_valid(buffer, cursors);

    return deleted;
}

text_buffer_delete_indentation_forward :: (buffer: *Text_Buffer, cursors: *Text_Cursors, undo_modifier := Undo_Modifier.NONE) -> string {
    ProfileZone("text_buffer_delete_indentation_forward");

    assert_valid(buffer, cursors);

    start_gb_index := text_buffer_get_gap_buffer_index_for_location(buffer, cursors.c0);
    gb_index       := start_gb_index;
    gap_buffer_move_gap_to(*buffer.gb, gb_index);

    while gb_index < buffer.gb.count {
        byte := buffer.gb[gb_index];
        if byte != #char " " && byte != #char "\t" {
            break;
        }

        gb_index += 1;
    }

    delete_count := max(gb_index - start_gb_index, 0);
    if delete_count == 0 {
        return "";
    }

    line_to_invalidate := cursors.c0.y;

    deleted_bytes := gap_buffer_delete_forward(*buffer.gb, delete_count);
    deleted       := cast(string, deleted_bytes);

    discard_unapplied_edits(buffer);

    edit := array_add(*buffer.edits);
    edit.type = .DELETE_FORWARD;
    edit.text = arena_push_string(buffer.edit_text_arena, deleted);
    edit.text_mark = arena_get_mark(buffer.edit_text_arena);
    edit.gb_index_before = start_gb_index;
    edit.gb_index_after = start_gb_index; sanity_assert(edit.gb_index_after == buffer.gb.gap_index);
    edit.cursor0_for_edit_before = cursors.c0;
    edit.cursor0_for_edit_after = cursors.c0;
    edit.cursor0_for_display_before = cursors.c0;
    edit.cursor0_for_display_after = cursors.c0;
    edit.cursor1_for_display_before = cursors.c1;
    edit.cursor1_for_display_after = cursors.c0;

    if undo_modifier == .FUSE {
        maybe_fuse_last_edits(buffer.edits);
    } else if undo_modifier == .CAN_AUTOFUSE {
        maybe_fuse_last_edits(buffer.edits, is_autofuse = true);
    }

    buffer.applied_edit_count = buffer.edits.count;

    update_index_for_delete_forward(buffer, cursors, deleted);

    text_cursors_join(cursors);
    text_cursors_horizontal_move_was_explicit(cursors);

    invalidate_chunk_for_line(buffer, line_to_invalidate);

    assert_valid(buffer, cursors);

    return deleted;
}

text_buffer_delete_line :: (buffer: *Text_Buffer, cursors: *Text_Cursors) -> string {
    ProfileZone("text_buffer_delete_line");

    assert_valid(buffer, cursors);

    line_end := text_buffer_get_end_of_line(buffer, cursors.c0.y);

    start_gb_index := text_buffer_get_gap_buffer_index_for_location(buffer, cursors.c0);
    end_gb_index   := text_buffer_get_gap_buffer_index_for_location(buffer, line_end);
    delete_count   := end_gb_index - start_gb_index;

    is_newline := false;
    if delete_count == 0 {
        line_end     = text_buffer_get_end_of_line(buffer, cursors.c0.y, include_newline = true);
        end_gb_index = text_buffer_get_gap_buffer_index_for_location(buffer, line_end);
        delete_count = end_gb_index - start_gb_index;
        sanity_assert(delete_count <= 1);

        if delete_count == 0 {
            return ""; // End of document
        }

        sanity_assert(buffer.gb[start_gb_index] == "\n");

        is_newline = true;
    }

    line_to_invalidate := cursors.c0.y;

    // If this was just the newline at the end, we are deleting it here. Otherwise, we are deleting
    // everything but the newline, and we may yet delete the newline if we find that the text only
    // contained whitespace.
    gap_buffer_move_gap_to(*buffer.gb, start_gb_index);
    deleted_bytes := gap_buffer_delete_forward(*buffer.gb, delete_count);
    deleted       := cast(string, deleted_bytes);

    // gap_buffer clamps, but we should have calculated the indices correctly in this case.
    sanity_assert(deleted_bytes.count == delete_count);

    if contains_only_whitespace(deleted) && !is_newline {
        // Delete the newline also, if any. We do this by telling the gap buffer to delete
        // additional 1 or 2 bytes (depending CRLF or LF), and then modifying our deleted array. We
        // can do this, because we moved the gap before we started.
        bytes := gap_buffer_get_bytes_after_gap(buffer.gb);
        if bytes.count && bytes[0] == "\n" {
            gap_buffer_delete_forward(*buffer.gb, 1);
            deleted.count += 1;
        }

        // If there is no newline at the end, we should be on the last line of the document.
    }

    discard_unapplied_edits(buffer);

    edit := array_add(*buffer.edits);
    edit.type = .DELETE_FORWARD;
    edit.text = arena_push_string(buffer.edit_text_arena, deleted);
    edit.text_mark = arena_get_mark(buffer.edit_text_arena);
    edit.gb_index_before = start_gb_index;
    edit.gb_index_after = start_gb_index; sanity_assert(edit.gb_index_after == buffer.gb.gap_index);
    edit.cursor0_for_edit_before = cursors.c0;
    edit.cursor0_for_edit_after = cursors.c0;
    edit.cursor0_for_display_before = cursors.c0;
    edit.cursor0_for_display_after = cursors.c0;
    edit.cursor1_for_display_before = cursors.c1;
    edit.cursor1_for_display_after = cursors.c0;

    buffer.applied_edit_count = buffer.edits.count;

    update_index_for_delete_forward(buffer, cursors, deleted);

    text_cursors_join(cursors);
    text_cursors_horizontal_move_was_explicit(cursors);

    invalidate_chunk_for_line(buffer, line_to_invalidate);

    assert_valid(buffer, cursors);

    return deleted;
}

// __line_gb_index is a trusted parameter. If you set it, it better be right!
text_buffer_trim_line :: (buffer: *Text_Buffer, cursors: *Text_Cursors, undo_modifier := Undo_Modifier.NONE, __line_gb_index: s64 = -1) -> changed: bool {
    ProfileZone("text_buffer_trim_line");

    assert_valid(buffer, cursors);

    if undo_modifier == .OMIT {
        assert(buffer.edits.count == 0, "Omitting edits from history is only allowed before any edits are recorded.");
    }

    line_gb_index := ifx __line_gb_index == -1 then text_buffer_get_gap_buffer_index_for_line(buffer, cursors.c0.y) else __line_gb_index;
    line_view     := gap_buffer_make_view(buffer.gb, line_gb_index, buffer.line_bytes[cursors.c0.y],, temp);

    newline_length := ifx line_view.count && line_view[line_view.count - 1] == "\n" then 1 else 0;

    trailing_space_count := 0;
    for < String.slice(cast(string, line_view), 0, line_view.count - newline_length) {
        if !is_space(it) {
            break;
        }
        trailing_space_count += 1;
    }

    if trailing_space_count {
        line_to_invalidate := cursors.c0.y;

        original_cursor0 := cursors.c0;
        original_cursor1 := cursors.c1;

        // Okay to sutract bytes from chars, because all the whitespace is single-byte.
        cursors.c0.x = buffer.line_chars[cursors.c0.y] - trailing_space_count - newline_length;
        cursors.c1 = cursors.c0;

        gb_index := line_gb_index + line_view.count - trailing_space_count - newline_length;

        gap_buffer_move_gap_to(*buffer.gb, gb_index);
        deleted_bytes := gap_buffer_delete_forward(*buffer.gb, trailing_space_count);
        deleted       := cast(string, deleted_bytes);

        if undo_modifier != .OMIT {
            discard_unapplied_edits(buffer);

            edit := array_add(*buffer.edits);
            edit.type = .DELETE_FORWARD;
            edit.text = arena_push_string(buffer.edit_text_arena, deleted);
            edit.text_mark = arena_get_mark(buffer.edit_text_arena);
            edit.gb_index_before = gb_index;
            edit.gb_index_after = gb_index; sanity_assert(edit.gb_index_after == buffer.gb.gap_index);

            edit.cursor0_for_edit_before = cursors.c0;
            edit.cursor0_for_edit_after = cursors.c0;
            edit.cursor0_for_display_before = original_cursor0;
            edit.cursor0_for_display_after = cursors.c0;
            edit.cursor1_for_display_before = original_cursor1;
            edit.cursor1_for_display_after = cursors.c0;

            if undo_modifier == .FUSE {
                maybe_fuse_last_edits(buffer.edits);
            } else if undo_modifier == .CAN_AUTOFUSE {
                maybe_fuse_last_edits(buffer.edits, is_autofuse = true);
            }

            buffer.applied_edit_count = buffer.edits.count;
        }

        update_index_for_delete_forward(buffer, cursors, deleted);

        text_cursors_join(cursors);
        text_cursors_horizontal_move_was_explicit(cursors);

        invalidate_chunk_for_line(buffer, line_to_invalidate);

        assert_valid(buffer, cursors);
    }

    return cast(bool, trailing_space_count);
}

text_buffer_indent_line :: (buffer: *Text_Buffer, cursors: *Text_Cursors, indentation_level: s64, undo_modifier := Undo_Modifier.NONE) -> changed: bool {
    ProfileZone("text_buffer_indent_line");

    assert_valid(buffer, cursors);

    if undo_modifier == .OMIT {
        assert(buffer.edits.count == 0, "Omitting edits from history is only allowed before any edits are recorded.");
    }

    indentation_level = max(indentation_level, 0);

    // This routine assumes this is a ascii. Actually, it assumes it is exactly space,
    // but that part could be improved.
    INDENTATION_VALUE: u8 : #char " ";

    original_cursor0 := cursors.c0;
    original_cursor1 := cursors.c1;

    line_gb_index := text_buffer_get_gap_buffer_index_for_line(buffer, cursors.c0.y);

    line_start := line_gb_index;
    line_end   := line_gb_index + buffer.line_bytes[cursors.c0.y] - 1;

    // TODO(jt): @Speed SIMD this!
    space_count := 0;
    for line_start..line_end {
        if buffer.gb[it] != INDENTATION_VALUE {
            break;
        }
        space_count += 1;
    }

    changed := false;
    if space_count > indentation_level {
        line_to_invalidate := cursors.c0.y;

        delete_count := space_count - indentation_level;

        gap_buffer_move_gap_to(*buffer.gb, line_gb_index + space_count);
        gb_index_before := buffer.gb.gap_index;

        gap_buffer_delete_backward(*buffer.gb, delete_count);
        gb_index_after := buffer.gb.gap_index;

        buffer.line_bytes[cursors.c0.y] -= delete_count;
        buffer.line_chars[cursors.c0.y] -= delete_count;

        edit_cursor_before: Text_Location = original_cursor0;
        edit_cursor_before.x = space_count;
        edit_cursor_after: Text_Location = original_cursor0;
        edit_cursor_after.x = indentation_level;

        display_cursor_after: Text_Location = original_cursor0;
        display_cursor_after.x = indentation_level;

        if undo_modifier != .OMIT {
            discard_unapplied_edits(buffer);

            edit := array_add(*buffer.edits);
            edit.type = .DELETE_BACKWARD_MEMSET;
            edit.memset_value = INDENTATION_VALUE;
            edit.memset_count = delete_count;
            edit.gb_index_before = gb_index_before;
            edit.gb_index_after  = gb_index_after;
            edit.cursor0_for_edit_before = edit_cursor_before;
            edit.cursor0_for_edit_after = edit_cursor_after;
            edit.cursor0_for_display_before = original_cursor0;
            edit.cursor0_for_display_after = display_cursor_after;
            edit.cursor1_for_display_before = original_cursor1;
            edit.cursor1_for_display_after = display_cursor_after;

            if undo_modifier == .FUSE {
                maybe_fuse_last_edits(buffer.edits);
            } else if undo_modifier == .CAN_AUTOFUSE {
                maybe_fuse_last_edits(buffer.edits, is_autofuse = true);
            }

            buffer.applied_edit_count = buffer.edits.count;
        }

        cursors.c0 = display_cursor_after;
        cursors.c1 = display_cursor_after;

        text_cursors_horizontal_move_was_explicit(cursors);

        invalidate_chunk_for_line(buffer, line_to_invalidate);

        changed = true;
    } else if indentation_level > space_count {
        line_to_invalidate := cursors.c0.y;

        insert_count := indentation_level - space_count;

        gap_buffer_move_gap_to(*buffer.gb, line_gb_index + space_count);
        gb_index_before := buffer.gb.gap_index;

        gap_buffer_insert(*buffer.gb, INDENTATION_VALUE, insert_count);
        gb_index_after := buffer.gb.gap_index;

        buffer.line_bytes[cursors.c0.y] += insert_count;
        buffer.line_chars[cursors.c0.y] += insert_count;

        edit_cursor_before: Text_Location = original_cursor0;
        edit_cursor_before.x = space_count;
        edit_cursor_after: Text_Location = original_cursor0;
        edit_cursor_after.x = indentation_level;

        display_cursor_after: Text_Location = original_cursor0;
        display_cursor_after.x = indentation_level;

        if undo_modifier != .OMIT {
            discard_unapplied_edits(buffer);

            edit := array_add(*buffer.edits);
            edit.type = .INSERT_FORWARD_MEMSET;
            edit.memset_value = INDENTATION_VALUE;
            edit.memset_count = insert_count;
            edit.gb_index_before = gb_index_before;
            edit.gb_index_after = gb_index_after;
            edit.cursor0_for_edit_before = edit_cursor_before;
            edit.cursor0_for_edit_after = edit_cursor_after;
            edit.cursor0_for_display_before = original_cursor0;
            edit.cursor0_for_display_after = display_cursor_after;
            edit.cursor1_for_display_before = original_cursor1;
            edit.cursor1_for_display_after = display_cursor_after;

            if undo_modifier == .FUSE {
                maybe_fuse_last_edits(buffer.edits);
            } else if undo_modifier == .CAN_AUTOFUSE {
                maybe_fuse_last_edits(buffer.edits, is_autofuse = true);
            }

            buffer.applied_edit_count = buffer.edits.count;
        }

        cursors.c0 = display_cursor_after;
        cursors.c1 = display_cursor_after;

        text_cursors_horizontal_move_was_explicit(cursors);

        invalidate_chunk_for_line(buffer, line_to_invalidate);

        changed = true;
    } else {
        cursors.c0.x = indentation_level;
        cursors.c1.x = indentation_level;

        text_cursors_horizontal_move_was_explicit(cursors);
    }

    assert_valid(buffer, cursors);

    return changed;
}

text_buffer_undo_edit :: (buffer: *Text_Buffer, cursors: *Text_Cursors) -> changed: bool {
    ProfileZone("text_buffer_undo_edit");

    assert_valid(buffer, cursors);

    if buffer.applied_edit_count == 0 {
        return false;
    }

    applied_count := 0;
    for < 0..buffer.applied_edit_count - 1 {
        edit := buffer.edits[it];

        // Note that cursor1 s not set here. This is fine because the stuff we call here doesn't
        // need it. (We just update index for insert/delete which only operates on cursor0.)
        //
        // TODO(jt): @Cleanup The one exception to the above is that switching to binary currently
        // zeroes both cursors, so we also need to pass cursor1 to update for insert. Maybe we
        // should redesign that?
        cursors.c0 = edit.cursor0_for_edit_after;
        gap_buffer_move_gap_to(*buffer.gb, edit.gb_index_after);

        if #complete edit.type == {
            case .INSERT_FORWARD; {
                deleted_bytes := gap_buffer_delete_backward(*buffer.gb, edit.text.count);
                sanity_assert(cast(string, deleted_bytes) == edit.text);

                update_index_for_delete_backward(buffer, cursors, cast(string, deleted_bytes));
            }

            case .INSERT_FORWARD_MEMSET; {
                deleted_bytes := gap_buffer_delete_backward(*buffer.gb, edit.memset_count);
                #if SANITY {
                    for deleted_bytes {
                        sanity_assert(it == edit.memset_value);
                    }
                }

                update_index_for_delete_backward(buffer, cursors, cast(string, deleted_bytes));
            }

            case .DELETE_FORWARD; {
                gap_buffer_insert(*buffer.gb, edit.text);
                update_index_for_insert(buffer, cursors, edit.text);

                sanity_assert(edit.cursor0_for_edit_before == edit.cursor0_for_edit_after);
                sanity_assert(edit.gb_index_before == edit.gb_index_after);
                // @Hack The cursor does not move when we "insert backward", but we don't have a
                // real insert backward, so we doctor the cursor and gap index so that the asserts
                // down below don't fire.
                cursors.c0 = edit.cursor0_for_edit_after;
                gap_buffer_move_gap_to(*buffer.gb, edit.gb_index_after);
            }

            case .DELETE_BACKWARD; {
                gap_buffer_insert(*buffer.gb, edit.text);
                update_index_for_insert(buffer, cursors, edit.text);
            }

            case .DELETE_BACKWARD_MEMSET; {
                gap_buffer_insert(*buffer.gb, edit.memset_value, edit.memset_count);
                update_index_for_insert(buffer, cursors, edit.memset_value, edit.memset_count);
            }
        };

        sanity_assert(cursors.c0 == edit.cursor0_for_edit_before);
        sanity_assert(buffer.gb.gap_index == edit.gb_index_before);
        cursors.c0 = edit.cursor0_for_display_before;
        cursors.c1 = edit.cursor1_for_display_before;

        applied_count += 1;

        text_cursors_horizontal_move_was_explicit(cursors);

        invalidate_chunk_for_line(buffer, min(edit.cursor0_for_edit_before.y, edit.cursor0_for_edit_after.y));

        if !(edit.flags & .FUSED_WITH_PREVIOUS) {
            break;
        }
    }

    buffer.applied_edit_count -= applied_count;

    assert_valid(buffer, cursors);

    return true;
}

text_buffer_redo_edit :: (buffer: *Text_Buffer, cursors: *Text_Cursors) -> changed: bool {
    ProfileZone("text_buffer_redo_edit");

    assert_valid(buffer, cursors);

    if buffer.applied_edit_count == buffer.edits.count {
        return false;
    }

    applied_count := 0;
    for buffer.applied_edit_count..buffer.edits.count - 1 {
        edit := buffer.edits[it];

        // Note that cursor1 s not set here. This is fine because the stuff we call here doesn't
        // need it. (We just update index for insert/delete which only operates on cursor0.)
        //
        // TODO(jt): @Cleanup The one exception to the above is that switching to binary currently
        // zeroes both cursors, so we also need to pass cursor1 to update for insert. Maybe we
        // should redesign that?
        cursors.c0 = edit.cursor0_for_edit_before;
        gap_buffer_move_gap_to(*buffer.gb, edit.gb_index_before);

        if #complete edit.type == {
            case .INSERT_FORWARD; {
                gap_buffer_insert(*buffer.gb, edit.text);
                update_index_for_insert(buffer, cursors, edit.text);
            }

            case .INSERT_FORWARD_MEMSET; {
                gap_buffer_insert(*buffer.gb, edit.memset_value, edit.memset_count);
                update_index_for_insert(buffer, cursors, edit.memset_value, edit.memset_count);
            }

            case .DELETE_FORWARD; {
                deleted_bytes := gap_buffer_delete_forward(*buffer.gb, edit.text.count);
                sanity_assert(cast(string, deleted_bytes) == edit.text);

                update_index_for_delete_forward(buffer, cursors, cast(string, deleted_bytes));
            }

            case .DELETE_BACKWARD; {
                deleted_bytes := gap_buffer_delete_backward(*buffer.gb, edit.text.count);
                sanity_assert(cast(string, deleted_bytes) == edit.text);

                update_index_for_delete_backward(buffer, cursors, cast(string, deleted_bytes));
            }

            case .DELETE_BACKWARD_MEMSET; {
                deleted_bytes := gap_buffer_delete_backward(*buffer.gb, edit.memset_count);
                #if SANITY {
                    for deleted_bytes {
                        sanity_assert(it == edit.memset_value);
                    }
                }

                update_index_for_delete_backward(buffer, cursors, cast(string, deleted_bytes));
            }
        };

        sanity_assert(cursors.c0 == edit.cursor0_for_edit_after);
        sanity_assert(buffer.gb.gap_index == edit.gb_index_after);
        cursors.c0 = edit.cursor0_for_display_after;
        cursors.c1 = edit.cursor1_for_display_after;

        applied_count += 1;

        text_cursors_horizontal_move_was_explicit(cursors);

        invalidate_chunk_for_line(buffer, min(edit.cursor0_for_edit_before.y, edit.cursor0_for_edit_after.y));

        if !(edit.flags & .FUSED_WITH_NEXT) {
            break;
        }
    }

    buffer.applied_edit_count += applied_count;

    assert_valid(buffer, cursors);

    return true;
}

text_buffer_can_read_at_location :: (buffer: Text_Buffer, loc: Text_Location) -> bool {
    return is_location_valid_for_reads(buffer, loc);
}

// Unwinds for OOB accesses.
// TODO(jt): Also do a text_buffer_get_char_at_location that would decode the byte.
text_buffer_get_byte_at_location :: (buffer: Text_Buffer, loc: Text_Location) -> u8 {
    assert_location_valid_for_reads(buffer, loc);

    gb_index := text_buffer_get_gap_buffer_index_for_location(buffer, loc);
    byte := buffer.gb[gb_index];

    return byte;
}

text_buffer_get_start :: (buffer: Text_Buffer) -> Text_Location {
    return { 0, 0 };
}

text_buffer_get_end :: (buffer: Text_Buffer) -> Text_Location {
    y := buffer.line_count - 1;
    x := buffer.line_chars[y];
    return { x, y };
}

text_buffer_get_start_of_line :: (buffer: Text_Buffer, line_index: s64) -> Text_Location {
    assert_line_valid(buffer, line_index);

    start: Text_Location = { 0, line_index };

    return start;
}

text_buffer_get_end_of_line :: (buffer: Text_Buffer, line_index: s64, include_newline := false) -> Text_Location {
    assert_line_valid(buffer, line_index);

    line_chars := buffer.line_chars[line_index];
    endx: s64;
    if include_newline || line_index == buffer.line_chars.count - 1 {
        endx = line_chars;
    } else {
        endx = line_chars - 1;
    }

    end: Text_Location = { endx, line_index };

    return end;
}

text_buffer_make_view_for_line :: (buffer: Text_Buffer, line_index: s64, include_newline := false, force_allocate := false) -> string /* Pointing to the internal gap buffer, or allocated with context.allocator */ {
    ProfileZone("text_buffer_make_view_for_line");

    assert_line_valid(buffer, line_index);

    line_bytes := buffer.line_bytes[line_index];

    start_index := text_buffer_get_gap_buffer_index_for_line(buffer, line_index);
    view        := gap_buffer_make_view(buffer.gb, start_index, line_bytes, force_allocate = force_allocate);

    if !include_newline && view.count && view[view.count - 1] == "\n" {
        view.count -= 1;
    }

    return cast(string, view);
}

text_buffer_get_byte_count_for_interval :: (buffer: Text_Buffer, _start: Text_Location, _end: Text_Location) -> s64 {
    ProfileZone("text_buffer_get_byte_count_for_interval");

    // For writes, because the interval can be totally empty and we are about to insert to it.
    assert_location_valid_for_writes(buffer, _start);
    assert_location_valid_for_writes(buffer, _end);

    start := _start;
    end   := _end;
    text_location_sort(*start, *end);

    start_index := text_buffer_get_gap_buffer_index_for_location(buffer, start);
    end_index   := text_buffer_get_gap_buffer_index_for_location(buffer, end);

    return end_index - start_index;
}

text_buffer_make_view_for_interval :: (buffer: Text_Buffer, _start: Text_Location, _end: Text_Location, force_allocate := false) -> string /* Pointing to the internal gap buffer, or allocated with context.allocator */ {
    ProfileZone("text_buffer_make_view_for_interval");

    // For writes, because the interval can be totally empty and we are about to insert to it.
    assert_location_valid_for_writes(buffer, _start);
    assert_location_valid_for_writes(buffer, _end);

    start := _start;
    end   := _end;
    text_location_sort(*start, *end);

    start_index := text_buffer_get_gap_buffer_index_for_location(buffer, start);
    end_index   := text_buffer_get_gap_buffer_index_for_location(buffer, end);

    view := gap_buffer_make_view(buffer.gb, start_index, end_index - start_index, force_allocate = force_allocate);

    return cast(string, view);
}

text_buffer_move_x :: (buffer: Text_Buffer, cursors: *Text_Cursors, delta: s64, selecting: bool) -> cursor_moved: bool {
    ProfileZone("text_buffer_move_x");

    assert_valid(buffer, cursors);

    original_cursor := cursors.c0;

    if delta > 0 {
        while delta > 0 {
            // Text_Location can be past the last non-newline character. However, the last line does not
            // have the newline character, so we only pretend it does.
            if cursors.c0.y == buffer.line_chars.count - 1 {
                cursors.c0.x = min(cursors.c0.x + 1, buffer.line_chars[cursors.c0.y]);
            } else if cursors.c0.x < buffer.line_chars[cursors.c0.y] - 1 {
                cursors.c0.x += 1;
            } else {
                cursors.c0.x = 0;
                cursors.c0.y += 1;
            }

            delta -= 1;
        }
    } else if delta < 0 {
        while delta < 0 {
            if cursors.c0.y == 0 {
                cursors.c0.x = max(cursors.c0.x - 1, 0);
            } else if cursors.c0.x > 0 {
                cursors.c0.x -= 1;
            } else {
                cursors.c0.x = buffer.line_chars[cursors.c0.y - 1] - 1;
                cursors.c0.y -= 1;
            }

            delta += 1;
        }
    }

    if !selecting {
        text_cursors_join(cursors);
    }
    text_cursors_horizontal_move_was_explicit(cursors);

    assert_valid_cursors(buffer, cursors);

    return original_cursor != cursors.c0;
}

text_buffer_move_y :: (buffer: Text_Buffer, cursors: *Text_Cursors, delta: s64, selecting: bool) -> cursor_moved: bool {
    ProfileZone("text_buffer_move_y");

    assert_valid(buffer, cursors);

    original_cursor := cursors.c0;

    cursors.c0.y = clamp(cursors.c0.y + delta, 0, buffer.line_chars.count - 1);
    if cursors.c0.y == buffer.line_chars.count - 1 {
        cursors.c0.x = clamp(cursors.x0_explicit, 0, buffer.line_chars[cursors.c0.y]);
    } else {
        cursors.c0.x = clamp(cursors.x0_explicit, 0, buffer.line_chars[cursors.c0.y] - 1);
    }

    if !selecting {
        text_cursors_join(cursors);
    }
    // horizontal move was *not* explicit

    assert_valid_cursors(buffer, cursors);

    return original_cursor != cursors.c0;
}

text_buffer_move_to :: (buffer: Text_Buffer, cursors: *Text_Cursors, _x: s64, _y: s64, selecting: bool) -> cursor_moved: bool {
    return /*inline?*/ text_buffer_move_to(buffer, cursors, { _x, _y }, selecting);
}

text_buffer_move_to :: (buffer: Text_Buffer, cursors: *Text_Cursors, loc: Text_Location, selecting: bool) -> cursor_moved: bool {
    ProfileZone("text_buffer_move_to");

    assert_valid(buffer, cursors);

    original_cursor := cursors.c0;

    y := clamp(loc.y, 0, buffer.line_count - 1);
    x: s64;
    if y == buffer.line_chars.count - 1 {
        x = clamp(loc.x, 0, buffer.line_chars[y]);
    } else {
        x = clamp(loc.x, 0, buffer.line_chars[y] - 1);
    }

    cursors.c0 = { x, y };

    if !selecting {
        text_cursors_join(cursors);
    }
    text_cursors_horizontal_move_was_explicit(cursors);

    assert_valid_cursors(buffer, cursors);

    return original_cursor != cursors.c0;
}

text_buffer_move_to_start :: (buffer: Text_Buffer, cursors: *Text_Cursors, selecting: bool) -> cursor_moved: bool {
    ProfileZone("text_buffer_move_to_start");

    assert_valid(buffer, cursors);

    original_cursor := cursors.c0;

    cursors.c0 = { 0, 0 };

    if !selecting {
        text_cursors_join(cursors);
    }
    text_cursors_horizontal_move_was_explicit(cursors);

    assert_valid_cursors(buffer, cursors);

    return original_cursor != cursors.c0;
}

text_buffer_move_to_end :: (buffer: Text_Buffer, cursors: *Text_Cursors, selecting: bool) -> cursor_moved: bool {
    ProfileZone("text_buffer_move_to_end");

    assert_valid(buffer, cursors);

    original_cursor := cursors.c0;

    y := buffer.line_chars.count - 1;
    x := buffer.line_chars[y];
    cursors.c0 = { x, y };

    if !selecting {
        text_cursors_join(cursors);
    }
    text_cursors_horizontal_move_was_explicit(cursors);

    assert_valid_cursors(buffer, cursors);

    return original_cursor != cursors.c0;
}

Modifier_For_Move_To_Start_Of_Line :: enum {
    AUTO;
    START_OF_LINE;
    START_OF_TEXT;
}

text_buffer_move_to_start_of_line :: (buffer: Text_Buffer, cursors: *Text_Cursors, selecting: bool, modifier := Modifier_For_Move_To_Start_Of_Line.AUTO) -> cursor_moved: bool {
    ProfileZone("text_buffer_move_to_start_of_line");

    assert_valid(buffer, cursors);

    original_cursor := cursors.c0;

    line_view := text_buffer_make_view_for_line(buffer, cursors.c0.y,, temp);

    first_nonspace_index := -1;
    for line_view {
        if !is_space(it) {
            first_nonspace_index = it_index;
            break;
        }
    }

    if #complete modifier == {
        case .AUTO; {
            if first_nonspace_index == -1 || cursors.c0.x == first_nonspace_index {
                cursors.c0.x = 0;
            } else {
                cursors.c0.x = first_nonspace_index;
            }
        }
        case .START_OF_LINE; {
            cursors.c0.x = 0;
        }
        case .START_OF_TEXT; {
            if first_nonspace_index == -1 {
                cursors.c0.x = 0;
            } else {
                cursors.c0.x = first_nonspace_index;
            }
        }
    }

    if !selecting {
        text_cursors_join(cursors);
    }
    text_cursors_horizontal_move_was_explicit(cursors);

    assert_valid_cursors(buffer, cursors);

    return original_cursor != cursors.c0;
}

text_buffer_move_to_end_of_line :: (buffer: Text_Buffer, cursors: *Text_Cursors, selecting: bool) -> cursor_moved: bool {
    ProfileZone("text_buffer_move_to_end_of_line");

    assert_valid(buffer, cursors);

    original_cursor := cursors.c0;

    cursors.c0 = text_buffer_get_end_of_line(buffer, cursors.c0.y);

    if !selecting {
        text_cursors_join(cursors);
    }
    text_cursors_horizontal_move_was_explicit(cursors);

    assert_valid_cursors(buffer, cursors);

    return original_cursor != cursors.c0;
}

//
// The procedures text_buffer_move_forward/backward_within used to move by word boundaries, but have been
// made more flexible so that text_buffer_expand_selection can rely on them for moving the cursors.
//
// This generalization made them simpler in some aspects and more complicated in others. The simplification is mostly
// around removing hacks for dealing with moving vertically. The search functions now return dy in addition to dx.
// The complication is that we now can not naively pass line views into the search functions, but instead have to pass
// arbitrary contiguous views, potentially crossing lines, until we either run out of bounds, or the search functions tell us to stop.
//
// We can consider containing the complexity inside this file and only exposing concrete usecases.
//
// -jt, 30 September 2026
//

text_buffer_move_forward_within :: (buffer: Text_Buffer, cursors: *Text_Cursors, selecting: bool, is_inside: (u32) -> bool, must_start_inside := false) -> cursor_moved: bool, cursor_y_moved: bool {
    ProfileZone("text_buffer_move_forward_within");

    assert_valid(buffer, cursors);

    original_cursor := cursors.c0;

    VIEW_STEP :: 128; // Must be at least 1.

    view_start_gb_index := text_buffer_get_gap_buffer_index_for_location(buffer, cursors.c0);
    view_end_gb_index   := view_start_gb_index + VIEW_STEP;
    view_end_gb_index   = min(view_end_gb_index, buffer.gb.count);

    if !buffer.binary_mode {
        while view_end_gb_index < buffer.gb.count && !is_utf8_char_boundary(buffer.gb[view_end_gb_index]) {
            view_end_gb_index += 1;
        }
    }

    view := cast(string, gap_buffer_make_view(buffer.gb, view_start_gb_index, view_end_gb_index - view_start_gb_index,, temp));

    found, _, ends_inside, dx_after_last_newline, dy := search_forward(view, is_inside, must_start_inside, buffer.binary_mode);
    cursors.c0.y += dy;
    if dy != 0 {
        cursors.c0.x = 0;
    }
    cursors.c0.x += dx_after_last_newline;

    while !found && view_start_gb_index < buffer.gb.count {
        view_start_gb_index = view_end_gb_index;
        view_end_gb_index   = view_start_gb_index + VIEW_STEP;
        view_end_gb_index   = min(view_end_gb_index, buffer.gb.count);

        if !buffer.binary_mode {
            while view_end_gb_index < buffer.gb.count && !is_utf8_char_boundary(buffer.gb[view_end_gb_index]) {
                view_end_gb_index += 1;
            }
        }

        view := cast(string, gap_buffer_make_view(buffer.gb, view_start_gb_index, view_end_gb_index - view_start_gb_index,, temp));

        found, _, ends_inside, dx_after_last_newline, dy = search_forward(view, is_inside, ends_inside, buffer.binary_mode);
        cursors.c0.y += dy;
        if dy != 0 {
            cursors.c0.x = 0;
        }
        cursors.c0.x += dx_after_last_newline;
    }

    if !selecting {
        text_cursors_join(cursors);
    }
    text_cursors_horizontal_move_was_explicit(cursors);

    assert_valid_cursors(buffer, cursors);

    return original_cursor != cursors.c0, original_cursor.y != cursors.c0.y;
}

text_buffer_move_backward_within :: (buffer: Text_Buffer, cursors: *Text_Cursors, selecting: bool, is_inside: (u32) -> bool, must_start_inside := false) -> cursor_moved: bool, cursor_y_moved: bool {
    ProfileZone("text_buffer_move_backward_within");

    assert_valid(buffer, cursors);

    original_cursor := cursors.c0;

    // Unlike when moving forward, the character alignment loop shortens the view,
    // so this must be at least the length of longest UTF8 character (if the text is indeed valid UTF8).
    VIEW_STEP :: 128;

    view_end_gb_index   := text_buffer_get_gap_buffer_index_for_location(buffer, cursors.c0);
    view_start_gb_index := view_end_gb_index - VIEW_STEP;
    view_start_gb_index = max(view_start_gb_index, 0);

    if !buffer.binary_mode {
        while view_start_gb_index < buffer.gb.count && !is_utf8_char_boundary(buffer.gb[view_start_gb_index]) {
            view_start_gb_index += 1;
        }
    }

    view := cast(string, gap_buffer_make_view(buffer.gb, view_start_gb_index, view_end_gb_index - view_start_gb_index,, temp));

    found, _, ends_inside, dx_after_last_newline, dy := search_backward(view, is_inside, must_start_inside, buffer.binary_mode);
    cursors.c0.y -= dy;
    if dy != 0 {
        cursors.c0.x = buffer.line_chars[cursors.c0.y];
    }
    cursors.c0.x -= dx_after_last_newline;

    while !found && view_start_gb_index > 0 {
        view_end_gb_index   = view_start_gb_index;
        view_start_gb_index = view_end_gb_index - VIEW_STEP;
        view_start_gb_index = max(view_start_gb_index, 0);

        if !buffer.binary_mode {
            while !is_utf8_char_boundary(buffer.gb[view_start_gb_index]) {
                view_start_gb_index += 1;
            }
        }

        view := cast(string, gap_buffer_make_view(buffer.gb, view_start_gb_index, view_end_gb_index - view_start_gb_index,, temp));

        found, _, ends_inside, dx_after_last_newline, dy = search_backward(view, is_inside, ends_inside, buffer.binary_mode);
        cursors.c0.y -= dy;
        if dy != 0 {
            cursors.c0.x = buffer.line_chars[cursors.c0.y];
        }
        cursors.c0.x -= dx_after_last_newline;
    }

    if !selecting {
        text_cursors_join(cursors);
    }
    text_cursors_horizontal_move_was_explicit(cursors);

    assert_valid_cursors(buffer, cursors);

    return original_cursor != cursors.c0, original_cursor.y != cursors.c0.y;
}

text_buffer_move_to_previous_blank_line :: (buffer: Text_Buffer, cursors: *Text_Cursors, selecting: bool) -> cursor_moved: bool {
    ProfileZone("text_buffer_move_to_previous_blank_line");

    assert_valid(buffer, cursors);

    original_cursor := cursors.c0;

    found := false;
    found_index := -1;
    {
        line_index := cursors.c0.y - 1;
        while !found && line_index >= 0 {
            line_view := text_buffer_make_view_for_line(buffer, line_index,, temp);

            // We can avoid utf8 parsing, because we are looking strictly for whitespace-only lines
            // and we scan them whole.
            blank := true;
            for line_view {
                if !is_space(it) {
                    blank = false;
                    break;
                }
            }

            if blank {
                found = true;
                found_index = line_index;
            }

            line_index -= 1;
        }
    }

    if found {
        text_buffer_move_y(buffer, cursors, found_index - cursors.c0.y, selecting);
    } else {
        text_buffer_move_y(buffer, cursors, -1, selecting);
    }

    assert_valid_cursors(buffer, cursors);

    return original_cursor != cursors.c0;
}

text_buffer_move_to_next_blank_line :: (buffer: Text_Buffer, cursors: *Text_Cursors, selecting: bool) -> cursor_moved: bool {
    ProfileZone("text_buffer_move_to_next_blank_line");

    assert_valid(buffer, cursors);

    original_cursor := cursors.c0;

    found := false;
    found_index := -1;
    {
        line_index := cursors.c0.y + 1;
        while !found && line_index < buffer.line_bytes.count {
            line_view := text_buffer_make_view_for_line(buffer, line_index,, temp);

            // We can avoid utf8 parsing, because we are looking strictly for whitespace-only lines
            // and we scan them whole.
            blank := true;
            for line_view {
                if !is_space(it) {
                    blank = false;
                    break;
                }
            }

            if blank {
                found = true;
                found_index = line_index;
            }

            line_index += 1;
        }
    }

    if found {
        text_buffer_move_y(buffer, cursors, found_index - cursors.c0.y, selecting);
    } else {
        text_buffer_move_y(buffer, cursors, 1, selecting);
    }

    assert_valid_cursors(buffer, cursors);

    return original_cursor != cursors.c0;
}

text_buffer_expand_selection :: (buffer: Text_Buffer, cursors: *Text_Cursors, same_line := true) -> cursor_moved: bool {
    ProfileZone("text_buffer_expand_selection");

    assert_valid(buffer, cursors);

    text_location_sort(*cursors.c0, *cursors.c1);

    // Grow selection somewhat systematically: alphanumeric -> underscore -> punctuation -> indentation -> newlines.
    // This is not as nice as growing based on the parse tree, but behaves okay for most programming language text.

    backward := text_buffer_move_backward_within(buffer, cursors, true, is_alnum32, must_start_inside = true);
    swap(*cursors.c0, *cursors.c1);
    forward := text_buffer_move_forward_within(buffer, cursors, true, is_alnum32, must_start_inside = true);

    matchers: [] (c: u32) -> bool;
    if same_line {
        matchers = [
            (c: u32) -> bool { return c == #char "_"; },
            is_punct32,
            is_nonnewline_space32,
        ];
    } else {
        matchers = [
            (c: u32) -> bool { return c == #char "_"; },
            is_punct32,
            is_nonnewline_space32,
            is_newline32,
        ];
    }

    for matchers {
        if backward || forward {
            break;
        }

        swap(*cursors.c0, *cursors.c1);
        backward = text_buffer_move_backward_within(buffer, cursors, true, it, must_start_inside = true);
        swap(*cursors.c0, *cursors.c1);
        forward = text_buffer_move_forward_within(buffer, cursors, true, it, must_start_inside = true);
    }

    text_cursors_horizontal_move_was_explicit(cursors);

    assert_valid_cursors(buffer, cursors);

    return forward || backward;
}

text_buffer_clamp_cursors :: (buffer: Text_Buffer, cursors: *Text_Cursors) {
    clamp_location(buffer, *cursors.c0);
    clamp_location(buffer, *cursors.c1);
}

text_buffer_switch_to_binary_mode :: (buffer: *Text_Buffer, cursors: *Text_Cursors) {
    buffer.binary_mode = true;

    array_reset_keeping_memory(*buffer.line_bytes);
    array_reset_keeping_memory(*buffer.line_chars);
    buffer.line_count = 0;

    add_line(buffer);

    // TODO(jt): The edit cursors become invalid after we switch to binary_mode. We currently
    // destroy the undo history to avoid that, but we could recompute the edit cursor positions
    // instead. We can preserve cursors by converting them to gap buffer indices and back.
    array_reset_keeping_memory(*buffer.edits);
    if (buffer.edit_text_arena != buffer.arena) {
        arena_pop_to_mark(buffer.edit_text_arena, buffer.edit_text_arena_mark);
    }

    buffer.applied_edit_count = 0;

    for buffer.gb {
        lb := peek_pointer(buffer.line_bytes);
        lc := peek_pointer(buffer.line_chars);

        lb.* += 1;
        lc.* += 1;

        if it == #char "\n" {
            add_line(buffer);
        }
    }

    // TODO(jt): Preserve cursor when pasting binary data from clipboard, although apparently it
    // isn't that easy to get binary data from the clipboard. We can preserve cursors by converting
    // them to gap buffer indices and back.
    cursors.* = {};

    buffer.line_count = buffer.line_bytes.count;

    invalidate_chunk_for_line(buffer, 0);
}

text_buffer_get_gap_buffer_index_for_line :: (buffer: Text_Buffer, line_index: s64) -> s64 {
    ProfileZone("text_buffer_get_gap_buffer_index_for_line");

    assert_line_valid(buffer, line_index);

    if line_index >= buffer.line_bytes.count {
        // We are past the last line. Return index past the last byte in the gap buffer.
        return buffer.gb.count;
    }

    ensure_chunk_for_line(buffer, line_index);

    chunk_index := line_index >> buffer.CHUNK_LINES_LOG2;
    index := buffer.chunks.gb_indices[chunk_index];

    // TODO(jt): @Speed SIMD this!
    for chunk_index * buffer.CHUNK_LINES..line_index - 1 {
        index += buffer.line_bytes[it];
    }

    return index;
}

text_buffer_get_gap_buffer_index_for_location :: (buffer: Text_Buffer, loc: Text_Location) -> s64 {
    ProfileZone("text_buffer_get_gap_buffer_index_for_location");

    assert_location_valid_for_writes(buffer, loc);

    line_index := loc.y;
    if line_index >= buffer.line_bytes.count {
        // We are past the last line. Return index past the last byte in the gap buffer.
        return buffer.gb.count;
    }

    ensure_chunk_for_line(buffer, line_index);

    chunk_index := line_index >> buffer.CHUNK_LINES_LOG2;
    index := buffer.chunks.gb_indices[chunk_index];

    // TODO(jt): @Speed SIMD this!
    for chunk_index * buffer.CHUNK_LINES..line_index - 1 {
        index += buffer.line_bytes[it];
    }

    if buffer.binary_mode {
        index += loc.x;
    } else if buffer.line_bytes[line_index] == buffer.line_chars[line_index] {
        // This is an ASCII only line
        index += loc.x;
    } else {
        // This is a UTF8 line. We have to count.
        for 0..loc.x - 1 {
            first_byte := buffer.gb[index];
            index += UTF8_LENGTH_FOR_STARTING_BYTE_CLAMPED[first_byte];
        }
    }

    return index;
}

text_buffer_context_allocator_lines :: (buffer: *Text_Buffer, body: Code, flags: For_Flags, iterators: Scope, body_scope: Scope) #expand {
    REVERSE :: cast(bool, flags & .REVERSE);
    POINTER :: cast(bool, flags & .POINTER);
    #assert !REVERSE "text_buffer_context_allocator_lines does not support reverse iteration";
    #assert !POINTER "text_buffer_context_allocator_lines does not support pointer iteration";


    // We go straight to the gap buffer and count its indices manually, so that
    // we avoid the scan that text_buffer_get_gap_buffer_index_for_line
    // would have to do each time through the loop.
    //
    // Note that even though we pass in the context allocator, making of the view will only
    // allocate for one of the lines - the one that crosses the gap.
    gb_index := 0;
    for i: 0..buffer.line_count - 1 {
        it_index := i;
        it       := cast(string, gap_buffer_make_view(buffer.gb, gb_index, buffer.line_bytes[i],, context.allocator));

        gb_index += buffer.line_bytes[i];

        #scope_bind(iterators)(it, it_index);
        #insert,scope(body_scope) (remove = #assert(false)) body;
    }
}

text_buffer_temp_lines :: (buffer: *Text_Buffer, body: Code, flags: For_Flags, iterators: Scope, body_scope: Scope) #expand {
    REVERSE :: cast(bool, flags & .REVERSE);
    POINTER :: cast(bool, flags & .POINTER);
    #assert !REVERSE "text_buffer_temp_lines does not support reverse iteration";
    #assert !POINTER "text_buffer_temp_lines does not support pointer iteration";


    // We go straight to the gap buffer and count its indices manually, so that
    // we avoid the scan that text_buffer_get_gap_buffer_index_for_line
    // would have to do each time through the loop.
    //
    // Note that even though we pass in temp, making of the view will only
    // allocate for one of the lines - the one that crosses the gap.
    gb_index := 0;
    for i: 0..buffer.line_count - 1 {
        it_index := i;
        it       := cast(string, gap_buffer_make_view(buffer.gb, gb_index, buffer.line_bytes[i],, temp));

        gb_index += buffer.line_bytes[i];

        #scope_bind(iterators)(it, it_index);
        #insert,scope(body_scope) (remove = #assert(false)) body;
    }
}

#scope_file

assert_valid :: (buffer: Text_Buffer, cursors: Text_Cursors) {
    assert_valid_buffer(buffer);
    assert_valid_cursors(buffer, cursors);
}

assert_valid_cursors :: (buffer: Text_Buffer, cursors: Text_Cursors) {
    assert_location_valid_for_writes(buffer, cursors.c0);
    assert_location_valid_for_writes(buffer, cursors.c1);
}

assert_valid_buffer :: (buffer: Text_Buffer) {
    ProfileZone("assert_valid_buffer");

    assert(buffer.chunks != null);

    assert(buffer.line_bytes.count > 0, "Text_Buffer not initialized (has to have at least one line). Call text_buffer_init().");
    assert(buffer.line_bytes.count == buffer.line_chars.count, "Line arrays desync");
    assert(buffer.line_bytes.count == buffer.line_count, "Line count desync");

    // This is too expensive to do in shipping builds. We completely recreate the line index and line chunks from
    // the buffer contents and compare.
    #if SANITY {
        if buffer.binary_mode {
            line_bytes: [..] s64;
            line_bytes.allocator = temp;

            array_reserve(*line_bytes, buffer.line_bytes.count);
            array_add(*line_bytes);

            view := cast(string, gap_buffer_make_view(buffer.gb, 0, buffer.gb.count,, temp));
            while view.count {
                if view[0] == "\n" {
                    line_bytes[line_bytes.count - 1] += 1;
                    array_add(*line_bytes);

                    advance(*view);
                } else {
                    line_bytes[line_bytes.count - 1] += 1;
                    advance(*view);
                }
            }

            assert(line_bytes.count == buffer.line_bytes.count);
            assert(line_bytes.count == buffer.line_chars.count);
            assert(line_bytes.count == buffer.line_count);

            for 0..line_bytes.count - 1 {
                want_bytes := line_bytes[it];
                want_chars := want_bytes;
                have_bytes := buffer.line_bytes[it];
                have_chars := buffer.line_chars[it];

                assert(want_bytes == have_bytes, "Different byte count on line %: % (computed) != % (stored)", it, want_bytes, have_bytes);
                assert(want_chars == have_chars, "Different char count on line %: % (computed) != % (stored)", it, want_chars, have_chars);
            }
        } else {
            line_bytes: [..] s64;
            line_chars: [..] s64;
            line_bytes.allocator = temp;
            line_chars.allocator = temp;

            array_reserve(*line_bytes, buffer.line_bytes.count);
            array_reserve(*line_chars, buffer.line_chars.count);
            array_add(*line_bytes);
            array_add(*line_chars);

            view := cast(string, gap_buffer_make_view(buffer.gb, 0, buffer.gb.count,, temp));
            while view.count {
                if view[0] == "\n" {
                    line_chars[line_chars.count - 1] += 1;
                    line_bytes[line_bytes.count - 1] += 1;

                    array_add(*line_bytes);
                    array_add(*line_chars);

                    advance(*view);
                } else {
                    _, codepoint_advance := find_next_utf8_char_boundary(view, 0);

                    line_chars[line_chars.count - 1] += 1;
                    line_bytes[line_bytes.count - 1] += codepoint_advance;

                    advance(*view, codepoint_advance);
                }
            }

            assert(line_bytes.count == line_chars.count);
            assert(line_bytes.count == buffer.line_bytes.count);
            assert(line_chars.count == buffer.line_chars.count);
            assert(line_bytes.count == buffer.line_count);
            for 0..line_bytes.count - 1 {
                want_chars := line_chars[it];
                have_chars := buffer.line_chars[it];
                want_bytes := line_bytes[it];
                have_bytes := buffer.line_bytes[it];

                assert(want_bytes == have_bytes, "Different byte count on line %: % (computed) != % (stored)", it, want_bytes, have_bytes);
                assert(want_chars == have_chars, "Different char count on line %: % (computed) != % (stored)", it, want_chars, have_chars);
            }
        }

        assert(buffer.chunks.gb_indices[0] == 0);

        for 1..buffer.chunks.gb_indices_highest_valid {
            prev_chunk_gb_index   := buffer.chunks.gb_indices[it - 1];
            prev_chunk_line_index := (it - 1) * buffer.CHUNK_LINES;

            gb_index := prev_chunk_gb_index;
            for prev_chunk_line_index..min(prev_chunk_line_index + buffer.CHUNK_LINES - 1, buffer.line_count - 1) {
                gb_index += buffer.line_bytes[it];
            }

            assert(buffer.chunks.gb_indices[it] == gb_index);
        }
    }
}

assert_line_valid :: (buffer: Text_Buffer, line_index: s64) {
    assert(is_line_valid(buffer, line_index), "Invalid line! line_index: %, line_count: %",
           line_index, buffer.line_count);
}

assert_location_valid_for_reads :: (buffer: Text_Buffer, loc: Text_Location) {
    assert(is_location_valid_for_reads(buffer, loc), "Invalid location for reads! loc: %, line_count: %, line_chars[%]: %",
           loc, buffer.line_count, loc.y, ifx loc.y < buffer.line_count then tprint("%", buffer.line_chars[loc.y]) else "<out of bounds>");
}

assert_location_valid_for_writes :: (buffer: Text_Buffer, loc: Text_Location) {
    assert(is_location_valid_for_writes(buffer, loc), "Invalid location for writes! loc: %, line_count: %, line_chars[%]: %",
           loc, buffer.line_count, loc.y, ifx loc.y < buffer.line_count then tprint("%", buffer.line_chars[loc.y]) else "<out of bounds>");
}

is_line_valid :: (buffer: Text_Buffer, line_index: s64) -> bool {
    return line_index < buffer.line_count;
}

is_location_valid_for_reads :: (buffer: Text_Buffer, loc: Text_Location) -> bool {
    // For reading, the location must not go past the last non-newline character, or past the last
    // character on the last line, where there is no newline at the end.
    return loc.y >= 0 && loc.y < buffer.line_count && loc.x >= 0 && loc.x < buffer.line_chars[loc.y];
}

is_location_valid_for_writes :: (buffer: Text_Buffer, loc: Text_Location) -> bool {
    // For writing, the location can go past the last non-newline character, or past the last
    // character on the last line, where there is no newline at the end. This is analogous to
    // array_insert at the end not being an error.
    return loc.y >= 0 && loc.y < buffer.line_count && loc.x >= 0 && loc.x <= buffer.line_chars[loc.y];
}

clamp_location :: (buffer: Text_Buffer, loc: *Text_Location) {
    loc.y = clamp(loc.y, 0, buffer.line_count - 1);
    if loc.y == buffer.line_count - 1 {
        loc.x = clamp(loc.x, 0, buffer.line_chars[loc.y]); // Can go one past the last character on the last line.
    } else {
        loc.x = clamp(loc.x, 0, buffer.line_chars[loc.y] - 1); // Nonlast lines must end with newline, so there is always at least one character there.
    }
}

// discard_unapplied_edits should be called each time add a new edit, otherwise you get inconsistent
// undo log. We could change this into a push_edit procedure, but some callsites want to see through
// this abstraction, so for now this is how it is.  -jt, 19 July 2026.
discard_unapplied_edits :: (buffer: *Text_Buffer) {
    if buffer.edits.count && buffer.applied_edit_count < buffer.edits.count {

        // Edit texts are allocated in order they were created. To hose everything beyond a certain
        // point, use the restore mark from the beginning of that chain.
        //
        // However, we can only do it if we have a unique arena for the edit text.
        if buffer.arena != buffer.edit_text_arena {
            if buffer.applied_edit_count == 0 {
                // If all edits are unapplied, we pop to the original state when we received the arena.
                arena_pop_to_mark(buffer.edit_text_arena, buffer.edit_text_arena_mark);
            } else {
                // Otherwise, we scan backwards to an edit that has a mark defined. (Not all edits
                // have a mark, because they could be just memsetting.) If we don't find, it we pop
                // to the original restore mark.

                edit_index := buffer.applied_edit_count - 1;
                edit       := *buffer.edits[edit_index];

                while edit.text_mark.allocated == -1 && edit_index > 0 {
                    edit_index -= 1;
                    edit        = *buffer.edits[edit_index];
                }

                if edit.text_mark.allocated == -1 {
                    sanity_assert(edit_index == 0);
                    if edit_index == 0 {
                        arena_pop_to_mark(buffer.edit_text_arena, buffer.edit_text_arena_mark);
                    }
                } else {
                    arena_pop_to_mark(buffer.edit_text_arena, edit.text_mark);
                }
            }
        }

        buffer.edits.count = buffer.applied_edit_count;
    }
}

// c1 must be handled at the caller level, with the exception that this sets it when switching to binary mode.
update_index_for_insert :: (buffer: *Text_Buffer, cursors: *Text_Cursors, value: u8, count: s64) {
    ProfileZone("update_index_for_insert (memset)");

    if count == 0 {
        return;
    }

    if value <= 127 {
        if value == "\n" {
            line_start := text_buffer_get_start_of_line(buffer, cursors.c0.y);

            byte_count_before_cursor := text_buffer_get_byte_count_for_interval(buffer, line_start, cursors.c0);
            char_count_before_cursor := cursors.c0.x;

            byte_count_after_cursor  := buffer.line_bytes[cursors.c0.y] - byte_count_before_cursor;
            char_count_after_cursor  := buffer.line_chars[cursors.c0.y] - char_count_before_cursor;

            buffer.line_bytes[cursors.c0.y] += 1 - byte_count_after_cursor;
            buffer.line_chars[cursors.c0.y] += 1 - char_count_after_cursor;

            cursors.c0.y += 1;
            cursors.c0.x = 0;

            for 0..count - 2 {
                insert_line(buffer, cursors.c0.y + 1, 1, 1);
                cursors.c0.y += 1;
            }

            insert_line(buffer, cursors.c0.y + 1, byte_count_after_cursor, char_count_after_cursor);
        } else {
            buffer.line_bytes[cursors.c0.y] += count;
            buffer.line_chars[cursors.c0.y] += count;

            cursors.c0.x += count;
        }
    } else {
        // If the value is not ascii, it can be a a start of a UTF8 sequence, but the UTF8 encoding makes it
        // impossible for two identical bytes to follow each other, unless they are ascii. If the count is one,
        // a valid byte could follow in a later edit, but each edit must leave the buffer in a valid (utf8) state.
        text_buffer_switch_to_binary_mode(buffer, cursors);
    }
}

// c1 must be handled at the caller level, with the exception that this sets it when switching to binary mode.
//
// TODO(jt): @Speed This is super slow on large data to the point that it takes the most of the
// time. We could parse lines with SIMD?
update_index_for_insert :: (buffer: *Text_Buffer, cursors: *Text_Cursors, _text: string) {
    ProfileZone("update_index_for_insert");

    text := _text;

    // While we could compute byte_count_before_cursor by asking our procedure to do that for
    // every line, that procedure has to iterate the lines array, and it would result in quadractic
    // behavior (observable once the file is at about 1MB). Therefore, we ask the procedure to
    // compute it once in the beginning, where we don't know the initial state, and update it
    // ourselves throughout the rest of the insert.
    byte_count_before_cursor: s64;
    {
        line_start := text_buffer_get_start_of_line(buffer, cursors.c0.y);
        byte_count_before_cursor = text_buffer_get_byte_count_for_interval(buffer, line_start, cursors.c0);
    }

    if buffer.binary_mode {
        for text {
            if it == "\n" {
                count_after_cursor := buffer.line_bytes[cursors.c0.y] - byte_count_before_cursor;

                buffer.line_bytes[cursors.c0.y] += 1 - count_after_cursor;
                buffer.line_chars[cursors.c0.y] += 1 - count_after_cursor;

                insert_line(buffer, cursors.c0.y + 1, count_after_cursor, count_after_cursor);

                cursors.c0.y += 1;
                cursors.c0.x = 0;

                byte_count_before_cursor = 0;

                continue;
            }

            buffer.line_bytes[cursors.c0.y] += 1;
            buffer.line_chars[cursors.c0.y] += 1;

            cursors.c0.x += 1;

            byte_count_before_cursor += 1;
        }
    } else {
        while text.count {
            if text[0] == "\n" {
                byte_count_after_cursor := buffer.line_bytes[cursors.c0.y] - byte_count_before_cursor;
                char_count_after_cursor := buffer.line_chars[cursors.c0.y] - cursors.c0.x;

                advance(*text);

                buffer.line_bytes[cursors.c0.y] += 1 - byte_count_after_cursor;
                buffer.line_chars[cursors.c0.y] += 1 - char_count_after_cursor;

                insert_line(buffer, cursors.c0.y + 1, byte_count_after_cursor, char_count_after_cursor);

                cursors.c0.y += 1;
                cursors.c0.x = 0;

                byte_count_before_cursor = 0;

                continue;
            }

            // TODO(jt): @Speed if we are doing this from undo, we could get the advance from the table and skip the validation.
            valid, codepoint_advance := validate_utf8(text);
            if !valid {
                text_buffer_switch_to_binary_mode(buffer, cursors);
                return;
            }

            advance(*text, codepoint_advance);

            buffer.line_bytes[cursors.c0.y] += codepoint_advance;
            buffer.line_chars[cursors.c0.y] += 1;
            cursors.c0.x += 1;

            byte_count_before_cursor += codepoint_advance;
        }
    }
}

// c1 must be handled at the caller level. Does not actually modify c0, but it is passed by pointer for consistency.
update_index_for_delete_forward :: (buffer: *Text_Buffer, cursors: *Text_Cursors, _text: string) {
    ProfileZone("update_index_for_delete_forward");

    text := _text;

    // We used to call remove_line() in the place where we now increment remove_line_count, but that's quadratic
    // and took a long time for large deletions (such as when we hot-reload a file because of external change).
    // We now delete in batch at the end, and until then skip over soon-to-be-deleted lines.
    remove_line_index := cursors.c0.y + 1;
    remove_line_count := 0;

    while text.count {
        if text[0] == "\n" {
            assert(cursors.c0.y < buffer.line_bytes.count - 1);          // The last line can't have a newline.
            assert(cursors.c0.x == buffer.line_chars[cursors.c0.y] - 1); // The newline has to be the last char.

            buffer.line_chars[cursors.c0.y] -= 1;
            buffer.line_bytes[cursors.c0.y] -= 1;

            buffer.line_chars[cursors.c0.y] += buffer.line_chars[remove_line_index + remove_line_count];
            buffer.line_bytes[cursors.c0.y] += buffer.line_bytes[remove_line_index + remove_line_count];

            remove_line_count += 1;

            advance(*text);
            assert(text.count >= 0);
        } else {
            codepoint_advance: s64 = 1;
            if !buffer.binary_mode {
                _, codepoint_advance = find_next_utf8_char_boundary(text, 0);
            }

            buffer.line_chars[cursors.c0.y] -= 1;
            buffer.line_bytes[cursors.c0.y] -= codepoint_advance;

            advance(*text, codepoint_advance);
            assert(text.count >= 0);
        }
    }

    remove_lines(buffer, remove_line_index, remove_line_count);
}

// c1 must be handled at the caller level
update_index_for_delete_backward :: (buffer: *Text_Buffer, cursors: *Text_Cursors, _text: string) {
    ProfileZone("update_index_for_delete_backward");

    text := _text;

    while text.count {
        if text[text.count - 1] == "\n" {
            assert(cursors.c0.x == 0);
            assert(cursors.c0.y > 0);

            new_cursor_x := buffer.line_chars[cursors.c0.y - 1] - 1;

            buffer.line_chars[cursors.c0.y - 1] -= 1;
            buffer.line_bytes[cursors.c0.y - 1] -= 1;

            buffer.line_chars[cursors.c0.y - 1] += buffer.line_chars[cursors.c0.y];
            buffer.line_bytes[cursors.c0.y - 1] += buffer.line_bytes[cursors.c0.y];

            // TODO(jt): @Speed If this becomes a speed problem, try doing remove_lines, like update_index_for_delete_forward does.
            remove_line(buffer, cursors.c0.y);

            cursors.c0.x = new_cursor_x;
            cursors.c0.y -= 1;

            text.count -= 1;
            assert(text.count >= 0);
        } else {
            codepoint_advance: s64 = 1;
            if !buffer.binary_mode {
                _, codepoint_advance = find_previous_utf8_char_boundary(text, text.count);
            }

            if codepoint_advance {
                buffer.line_chars[cursors.c0.y] -= 1;
                buffer.line_bytes[cursors.c0.y] -= codepoint_advance;

                cursors.c0.x -= 1;

                text.count -= codepoint_advance;
                assert(text.count >= 0);
            }
        }
    }
}

add_line :: (buffer: *Text_Buffer) {
    sanity_assert(buffer.line_count == buffer.line_bytes.count);
    sanity_assert(buffer.line_count == buffer.line_chars.count);

    array_add(*buffer.line_bytes);
    array_add(*buffer.line_chars);
    buffer.line_count += 1;
}

insert_line :: (buffer: *Text_Buffer, index: s64, byte_count: s64, char_count: s64) {
    sanity_assert(buffer.line_count == buffer.line_bytes.count);
    sanity_assert(buffer.line_count == buffer.line_chars.count);

    array_insert_at(*buffer.line_bytes, byte_count, index);
    array_insert_at(*buffer.line_chars, char_count, index);
    buffer.line_count += 1;
}

remove_line :: (buffer: *Text_Buffer, index: s64) {
    sanity_assert(buffer.line_count == buffer.line_bytes.count);
    sanity_assert(buffer.line_count == buffer.line_chars.count);

    array_ordered_remove_by_index(*buffer.line_bytes, index);
    array_ordered_remove_by_index(*buffer.line_chars, index);
    buffer.line_count -= 1;
}

remove_lines :: (buffer: *Text_Buffer, index: s64, count: s64) {
    sanity_assert(buffer.line_count == buffer.line_bytes.count);
    sanity_assert(buffer.line_count == buffer.line_chars.count);

    assert(index >= 0);
    assert(index + count <= buffer.line_count);

    for index..buffer.line_count - count - 1 {
        buffer.line_bytes[it] = buffer.line_bytes[it + count];
        buffer.line_chars[it] = buffer.line_chars[it + count];
    }

    buffer.line_bytes.count -= count;
    buffer.line_chars.count -= count;
    buffer.line_count       -= count;
}

invalidate_chunk_for_line :: (buffer: Text_Buffer, line_index: s64) {
    // We edited at line_index, so every chunk above the one containing line_index is invalid.
    // The chunk containing the line stays valid.
    chunk_index := line_index >> buffer.CHUNK_LINES_LOG2;
    buffer.chunks.gb_indices_highest_valid = min(buffer.chunks.gb_indices_highest_valid, chunk_index);
}

ensure_chunk_for_line :: (buffer: Text_Buffer, line_index_to_ensure: s64) {
    chunk_index_to_ensure := line_index_to_ensure >> buffer.CHUNK_LINES_LOG2;

    if buffer.chunks.gb_indices.count <= chunk_index_to_ensure {
        new_count := chunk_index_to_ensure + 1;
        array_resize(*buffer.chunks.gb_indices, new_count);
    }

    sanity_assert(buffer.chunks.gb_indices_highest_valid >= 0);

    for chunk_index: buffer.chunks.gb_indices_highest_valid + 1..chunk_index_to_ensure {
        sanity_assert(chunk_index > 0);
        prev_chunk_gb_index   := buffer.chunks.gb_indices[chunk_index - 1];
        prev_chunk_line_index := (chunk_index - 1) * buffer.CHUNK_LINES;

        // TODO(jt): @Speed SIMD this!
        gb_index := prev_chunk_gb_index;
        for line_index: prev_chunk_line_index..min(prev_chunk_line_index + buffer.CHUNK_LINES - 1, buffer.line_count - 1) {
            gb_index += buffer.line_bytes[line_index];
        }

        buffer.chunks.gb_indices[chunk_index] = gb_index;
    }

    buffer.chunks.gb_indices_highest_valid = chunk_index_to_ensure;
}

// Search a string view backward. If must_start_inside is true, stop at first byte/character not satisfying is_inside.
// If must_start_inside is false, first find a byte/character for which is_inside returns true, then act as if must_start_inside is true.
// dy is the number of newlines seen. dx_after_last_newline is the number of bytes/characters after the last newline (including).
search_backward :: (view: string, is_inside: (u32) -> bool, must_start_inside: bool, binary: bool) -> found: bool, starts_inside: bool, ends_inside: bool, dx_after_last_newline: s64, dy: s64 {
    if binary {
        found, starts_inside, ends_inside, dx_after_last_newline, dy := _search_backward(view, is_inside, must_start_inside, true);
        return found, starts_inside, ends_inside, dx_after_last_newline, dy;
    } else {
        found, starts_inside, ends_inside, dx_after_last_newline, dy := _search_backward(view, is_inside, must_start_inside, false);
        return found, starts_inside, ends_inside, dx_after_last_newline, dy;
    }
}

_search_backward :: (view: string, is_inside: (u32) -> bool, must_start_inside: bool, $binary: bool) -> found: bool, starts_inside: bool, ends_inside: bool, dx_after_last_newline: s64, dy: s64 {
    if view.count == 0 {
        return true, false, false, 0, 0;
    }

    inside_initialized := false;
    inside             := false;
    inside_on_start    := false;

    found := false;
    dx_after_last_newline := 0;
    dy := 0;

    ITERATOR :: #ifx binary then string_bytes_iter else Unicode.utf8_iter;
    for < :ITERATOR view {
        it_inside := is_inside(it);

        if !inside_initialized {
            inside             = it_inside;
            inside_on_start    = it_inside;
            inside_initialized = true;

            if must_start_inside && !inside {
                found = true;
                break;
            }
        }

        if inside && !it_inside {
            found = true;
            break;
        }

        if it_inside {
            inside = true;
        }

        dx_after_last_newline += 1;
        if it == #char "\n" {
            dx_after_last_newline = 1; // +1 for the \n we just crossed.
            dy += 1;
        }
    }

    return found, inside_on_start, inside, dx_after_last_newline, dy;
}

// Search a string view forward. If must_start_inside is true, stop at first byte/character not satisfying is_inside.
// If must_start_inside is false, first find a byte/character for which is_inside returns true, then act as if must_start_inside is true.
// dy is the number of newlines seen. dx_after_last_newline is the number of bytes/characters after the last newline (including).
search_forward :: (view: string, is_inside: (u32) -> bool, must_start_inside: bool, binary: bool) -> found: bool, starts_inside: bool, ends_inside: bool, dx_after_last_newline: s64, dy: s64 {
    if binary {
        found, starts_inside, ends_inside, dx_after_last_newline, dy := _search_forward(view, is_inside, must_start_inside, true);
        return found, starts_inside, ends_inside, dx_after_last_newline, dy;
    } else {
        found, starts_inside, ends_inside, dx_after_last_newline, dy := _search_forward(view, is_inside, must_start_inside, false);
        return found, starts_inside, ends_inside, dx_after_last_newline, dy;
    }
}

_search_forward :: (view: string, is_inside: (u32) -> bool, must_start_inside: bool, $binary: bool) -> found: bool, starts_inside: bool, ends_inside: bool, dx_after_last_newline: s64, dy: s64 {
    if view.count == 0 {
        return true, false, false, 0, 0;
    }

    inside_initialized := false;
    inside             := false;
    inside_on_start    := false;

    found := false;
    dx_after_last_newline := 0;
    dy := 0;

    ITERATOR :: #ifx binary then string_bytes_iter else Unicode.utf8_iter;
    for :ITERATOR view {
        it_inside := is_inside(it);

        if !inside_initialized {
            inside             = it_inside;
            inside_on_start    = it_inside;
            inside_initialized = true;

            if must_start_inside && !inside {
                found = true;
                break;
            }
        }

        if inside && !it_inside {
            found = true;
            break;
        }

        if it_inside {
            inside = true;
        }

        dx_after_last_newline += 1;
        if it == #char "\n" {
            dx_after_last_newline = 0;
            dy += 1;
        }
    }

    return found, inside_on_start, inside, dx_after_last_newline, dy;
}

maybe_fuse_last_edits :: (edits: [] Edit, is_autofuse := false) {
    // The caller does not know whether we already have something in our undo buffer, so let's only
    // do the fusing there's at least two things.
    if edits.count > 1 {
        current  := *edits[edits.count - 1];
        previous := *edits[edits.count - 2];

        if is_autofuse {
            if current.type != previous.type {
                return;
            }

            // We could theoretically count memset edits here.
            if !is_simple_edit(current.text)   return;
            if !is_simple_edit(previous.text)  return;
        }

        current.flags  |= .FUSED_WITH_PREVIOUS;
        previous.flags |= .FUSED_WITH_NEXT;
    }
}

is_simple_edit :: (text: string) -> bool {
    if text != " " && text != "\n" && text != "\r\n" {
        if text.count && text.count == UTF8_LENGTH_FOR_STARTING_BYTE_CLAMPED[text[0]] {
            return true;
        }
    }

    return false;
}
