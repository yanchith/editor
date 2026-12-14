modal_interaction_align_procs: Modal_Interaction_Procs = {
    get_action_text,
    init,
    handle_event,
    advance,
    cancel,
};

#scope_file

get_action_text :: (editor: *Editor, platform: Platform, input: Input) -> /* Static */ string {
    return "Align: ";
}

init :: (editor: *Editor, platform: Platform, input: Input, params: *void) {

}

handle_event :: (editor: *Editor, event: Input_Event, platform: Platform, input: Input) -> handled: bool {
    return false;
}

advance :: (editor: *Editor, platform: Platform, input: Input) {
    mi := *editor.modal_interaction;
    sanity_assert(mi.open);
    if !mi.open {
        return;
    }

    panel := get_panel_for_active_view(editor);
    sanity_assert(panel != null);
    if !panel {
        return;
    }

    if panel.view.kind != .DOCUMENT {
        return;
    }

    input_text := text_buffer_make_view_for_line(mi.buffer, 0,, temp);
    input_text = String.trim(input_text);
    if !input_text.count {
        editor_log(editor, "Align pattern must contain non-whitespace characters");
        close_modal_interaction(editor, platform, input);
        return;
    }

    view := *panel.view._document;
    document := view.document;

    if document.flags & .READONLY {
        editor_log(editor, "Can not align read-only documents");
        close_modal_interaction(editor, platform, input);
        return;
    }

    y0 := min(view.cursors.c0.y, view.cursors.c1.y);
    y1 := max(view.cursors.c0.y, view.cursors.c1.y);

    view.selecting = false;

    max_align_x := 0;
    for y0..y1 {
        line := text_buffer_make_view_for_line(document.buffer, it,, temp);
        found_index := String.find_index_from_left(line, input_text);
        if found_index == -1 {
            continue;
        }

        prefix := String.slice(line, 0, found_index);
        prefix = String.trim_right(prefix);

        align_x := count_utf8_chars(prefix) + 1; // +1, because we always add a space
        if align_x > max_align_x {
            max_align_x = align_x;
        }
    }

    INDENTATION_VALUE :: #char " ";

    changed := false;
    for y0..y1 {
        line := text_buffer_make_view_for_line(document.buffer, it,, temp);
        found_index := String.find_index_from_left(line, input_text);
        if found_index == -1 {
            continue;
        }

        align_x := count_utf8_chars(String.slice(line, 0, found_index));
        delta := max_align_x - align_x;
        if delta > 0 {
            view.cursors.c0 = { align_x, it };
            view.cursors.c1 = { align_x, it };
            text_buffer_insert_ascii(*document.buffer, *view.cursors, INDENTATION_VALUE, delta, ifx changed then .FUSE else .NONE);
            changed = true;
        } else if delta < 0 {
            view.cursors.c0 = { align_x, it };
            view.cursors.c1 = { align_x, it };
            // TODO(jt): We should only be deleting INDENTATION_VALUE, not other whitespace. Make text_buffer_delete_backward_ascii?
            // Or maybe this should be implemented on the text buffer, like indent is...
            text_buffer_delete_backward(*document.buffer, *view.cursors, -delta, ifx changed then .FUSE else .NONE);
            changed = true;
        }
    }

    if changed {
        document.flags |= .MODIFIED_THIS_FRAME;
        document.flags |= .MODIFIED;
    }

    close_modal_interaction(editor, platform, input);
}

cancel :: (editor: *Editor, platform: Platform, input: Input) {
    close_modal_interaction(editor, platform, input);
}