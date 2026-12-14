mini_panel_search_procs: Mini_Panel_Procs = {
    get_action_text,
    can_select_text_line,
    init,
    update,
    poll,
    delete_backward,
    autocomplete,
    confirm,
    cancel,
};

#scope_file

SEARCH_LINE_NUMBER_PADDING :: 6;

Search_Userdata :: struct {
    original_x: s64; // Not used for directory listers.
    original_y: s64;
}

Search_Item_Userdata :: struct {
    x: s64;
    y: s64;
}

get_action_text :: (editor: *Editor, platform: Platform, input: Input) -> /* Temporary_Storage */ string {
    return tprint("%  Search: ", temp_right_pad(tprint("%", editor.mini_panel.items.count), 4));
}

can_select_text_line :: (editor: *Editor, platform: Platform, input: Input) -> bool {
    return false;
}

init :: (editor: *Editor, platform: Platform, input: Input) {
    mp := *editor.mini_panel;
    sanity_assert(mp.open);
    if !mp.open {
        return;
    }

    panel := get_panel_for_active_view(editor);
    sanity_assert(panel != null);
    if !panel {
        return;
    }

    userdata := arena_push(mp.arena, Search_Userdata);

    if #complete panel.view.kind == {
        case .DOCUMENT; {
            view := *panel.view._document;
            userdata.original_x = view.cursors.c0.x;
            userdata.original_y = view.cursors.c0.y;
        }
        case .DIRECTORY_LISTER; {
            view := *panel.view._directory_lister;
            userdata.original_x = 0;
            userdata.original_y = view.item_index;
        }
    }

    mp.userdata = userdata;
}

update :: (editor: *Editor, platform: Platform, input: Input, buffer_changed: bool, selected_item_changed: bool) {
    ProfileZone("mini_panel_search_update_proc");

    mp := *editor.mini_panel;
    sanity_assert(mp.open);
    if !mp.open {
        return;
    }

    panel := get_panel_for_active_view(editor);
    sanity_assert(panel != null);
    if !panel {
        return;
    }

    if buffer_changed {
        array_reset(*mp.items);
        arena_reset(mp.items_arena);

        array_reset_keeping_memory(*panel.highlights);
        panel.highlight_index = -1;

        search_text := text_buffer_make_view_for_line(mp.buffer, 0,, temp);
        search_parts, smartcase := line_search_prepare_parts(search_text,, temp);
        search_part_char_counts: [..] s64;
        search_part_char_counts.allocator = temp;
        for search_parts {
            array_add(*search_part_char_counts, count_utf8_chars(it));
        }

        if panel.view.kind == {
            case .DOCUMENT; {
                view := *panel.view._document;
                document := view.document;

                if document {
                    old_cursor_y   := view.cursors.c0.y;
                    new_item_index := -1;

                    // TODO(jt): @Speed This causes us to miss frames above 4MB buffers. It is serviceable
                    // up to about 64MB, but this definitely needs to be 100x faster. An easy win would be
                    // fan-out & collect threading, but we should also do SIMD.
                    {
                        push_allocator(arena_allocator(mp.items_arena)); // So that the one line that crosses the gap survives until the mini panel closes.
                        for :text_buffer_context_allocator_lines line_text, line_index: document.buffer {
                            found, found_indices := line_search(line_text, search_parts, smartcase,, temp);
                            if found {
                                s := line_text;

                                item_index := mp.items.count;
                                item := array_add(*mp.items);
                                item.text = s;
                                if document.buffer.binary_mode {
                                    item.flags |= .BINARY;
                                }

                                for fi, fi_index: found_indices {
                                    x0 := ifx document.buffer.binary_mode then fi else count_utf8_chars(String.slice(line_text, 0, fi));
                                    x1 := x0 + search_part_char_counts[fi_index];
                                    inline_array_maybe_add(*item.highlights, { x0, x1 });
                                }

                                // TODO(jt): @Incomplete It would be cool to add subhighlights here for each match on the line.
                                highlight := array_add(*panel.highlights);
                                highlight.x0 = item.highlights[0].x0;
                                highlight.x1 = item.highlights[item.highlights.count - 1].x1;
                                highlight.y  = line_index;

                                item.line_number_or_zero = line_index + 1;
                                item.line_number_padding = SEARCH_LINE_NUMBER_PADDING;

                                item_userdata := arena_push(mp.items_arena, Search_Item_Userdata);
                                item_userdata.x = item.highlights[0].x0;
                                item_userdata.y = line_index;

                                item.userdata = item_userdata;

                                if new_item_index == -1 && line_index >= old_cursor_y {
                                    new_item_index = item_index;
                                }
                            }
                        }
                    }

                    if new_item_index == -1 {
                        new_item_index = mp.items.count - 1;
                    }

                    if new_item_index != -1 {
                        mp.item_index = new_item_index;
                        panel.highlight_index = new_item_index;
                        selected_item_changed = true;
                    }
                }

            }

            case .DIRECTORY_LISTER; {
                view := *panel.view._directory_lister;
                directory_lister := view.directory_lister;

                if directory_lister {
                    // TODO(jt): @Cleanup We call it old_cursor_y here to disambiguate from
                    // item_index... because both a directory lister and the minipanel have them.
                    old_cursor_y   := view.item_index;
                    new_item_index := -1;

                    for directory_lister.items {
                        found, found_indices := line_search(it.text, search_parts, smartcase,, temp);
                        if found {
                            line_number_prefix := temp_right_pad(tprint("%  ", it_index + 1), 4);
                            s := sprint("%%", line_number_prefix, it.text,, arena_allocator(mp.items_arena));

                            item_index := mp.items.count;
                            item := array_add(*mp.items);
                            item.text = s;
                            for fi, fi_index: found_indices {
                                x0 := fi;
                                x1 := x0 + search_part_char_counts[fi_index];
                                inline_array_maybe_add(*item.highlights, { line_number_prefix.count + x0, line_number_prefix.count + x1 });
                            }

                            highlight := array_add(*panel.highlights);
                            highlight.x0 = item.highlights[0].x0;
                            highlight.x1 = item.highlights[item.highlights.count - 1].x1;
                            highlight.y  = it_index;

                            item_userdata := arena_push(mp.items_arena, Search_Item_Userdata);
                            item_userdata.x = 0;
                            item_userdata.y = it_index;

                            item.userdata = item_userdata;

                            if new_item_index == -1 && it_index >= old_cursor_y {
                                new_item_index = item_index;
                            }
                        }
                    }

                    if new_item_index == -1 {
                        new_item_index = mp.items.count - 1;
                    }

                    if new_item_index != -1 {
                        mp.item_index = new_item_index;
                        panel.highlight_index = new_item_index;
                        selected_item_changed = true;
                    }
                }
            }
        }

        mp.item_index = clamp(mp.item_index, 0, mp.items.count - 1);
    }

    if selected_item_changed {
        panel.highlight_index = mp.item_index;

        // Changing the mini panel buffer OR the selected item can put the index to -1 (in case
        // of search, -1 can only be achieved by changing the buffer), so in general we don't
        // want to assert the index points to the array.
        if mp.item_index >= 0 {
            item := *mp.items[mp.item_index];

            item_userdata: *Search_Item_Userdata = item.userdata;
            x := item_userdata.x;
            y := item_userdata.y;

            if panel.view.kind == {
                case .DOCUMENT; {
                    view := *panel.view._document;
                    document := view.document;

                    text_buffer_move_to(document.buffer, *view.cursors, x, y, view.selecting);

                    view.flags |= .CLAMP_SCROLL_TO_CURSOR;
                    view.flags |= .RECEIVED_INDIRECT_KEYBOARD_INTERACTION;
                }

                case .DIRECTORY_LISTER; {
                    view := *panel.view._directory_lister;
                    directory_lister := view.directory_lister;

                    view.item_index = clamp(y, 0, directory_lister.items.count);

                    view.flags |= .CLAMP_SCROLL_TO_ITEM_INDEX;
                    // TODO(jt): @Incomplete Allow the selected lister line to animate:
                    // view.flags |= .RECEIVED_INDIRECT_KEYBOARD_INTERACTION;
                }
            }
        }
    }
}

poll :: (editor: *Editor, platform: Platform, input: Input) {

}

delete_backward :: (editor: *Editor, platform: Platform, input: Input) -> buffer_changed: bool {
    mp := *editor.mini_panel;
    sanity_assert(mp.open);
    if !mp.open {
        return false;
    }

    gb := mp.buffer.gb;
    if gb.count {
        text_buffer_delete_backward(*mp.buffer, *mp.cursors, 1);
        return true;
    }

    return false;
}

autocomplete :: (editor: *Editor, platform: Platform, input: Input) -> buffer_changed: bool {
    return false;
}

confirm :: (editor: *Editor, platform: Platform, input: Input) -> buffer_changed: bool {
    mp := *editor.mini_panel;
    sanity_assert(mp.open);
    if !mp.open {
        return false;
    }

    panel := get_panel_for_active_view(editor);
    sanity_assert(panel != null);
    if !panel {
        return false;
    }

    if mp.items.count {
        assert(mp.item_index >= 0);
        item := *mp.items[mp.item_index];

        item_userdata: *Search_Item_Userdata = item.userdata;
        x := item_userdata.x;
        y := item_userdata.y;

        if panel.view.kind == {
            case .DOCUMENT; {
                view := *panel.view._document;
                document := view.document;

                if document {
                    text_buffer_move_to(document.buffer, *view.cursors, x, y, view.selecting);
                    view.flags |= .CLAMP_SCROLL_TO_CURSOR;

                    userdata: *Search_Userdata = mp.userdata;
                    push_cursor_location(view, { userdata.original_x, userdata.original_y });
                    editor_log(editor, "Mark set where search started");
                }
            }

            case .DIRECTORY_LISTER; {
                view := *panel.view._directory_lister;
                directory_lister := view.directory_lister;

                if directory_lister {
                    view.item_index = clamp(y, 0, directory_lister.items.count - 1);
                    view.flags |= .CLAMP_SCROLL_TO_ITEM_INDEX;
                }
            }
        }
    }

    array_reset_keeping_memory(*panel.highlights);
    panel.highlight_index = -1;

    close_mini_panel(editor, platform, input);

    return false;
}

cancel :: (editor: *Editor, platform: Platform, input: Input) {
    mp := *editor.mini_panel;
    sanity_assert(mp.open);
    if !mp.open {
        return;
    }

    panel := get_panel_for_active_view(editor);
    sanity_assert(panel != null);
    if !panel {
        return;
    }

    userdata: *Search_Userdata = mp.userdata;
    x := userdata.original_x;
    y := userdata.original_y;

    if panel.view.kind == {
        case .DOCUMENT; {
            view := *panel.view._document;
            document := view.document;

            if document {
                text_buffer_move_to(document.buffer, *view.cursors, x, y, view.selecting);
            }

            view.flags |= .CLAMP_SCROLL_TO_CURSOR;
        }

        case .DIRECTORY_LISTER; {
            view := *panel.view._directory_lister;
            directory_lister := view.directory_lister;

            if directory_lister {
                view.item_index = clamp(y, 0, directory_lister.items.count);
            }

            view.flags |= .CLAMP_SCROLL_TO_ITEM_INDEX;
        }
    }

    array_reset_keeping_memory(*panel.highlights);
    panel.highlight_index = -1;

    close_mini_panel(editor, platform, input);
}
