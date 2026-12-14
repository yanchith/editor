mini_panel_switch_view_procs: Mini_Panel_Procs = {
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

Switch_View_Item_Userdata :: struct {
    kind: View_Kind;
    pointer: *void;
}

get_action_text :: (editor: *Editor, platform: Platform, input: Input) -> /* Temporary_Storage */ string {
    return tprint("%  Switch view: ", temp_right_pad(tprint("%", editor.mini_panel.items.count), 4));
}

can_select_text_line :: (editor: *Editor, platform: Platform, input: Input) -> bool {
    return false;
}

init :: (editor: *Editor, platform: Platform, input: Input) {}

update :: (editor: *Editor, platform: Platform, input: Input, buffer_changed: bool, selected_item_changed: bool) {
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

        search_text := text_buffer_make_view_for_line(mp.buffer, 0,, temp);
        search_parts, smartcase := line_search_prepare_parts(search_text,, temp);
        search_part_char_counts: [..] s64;
        search_part_char_counts.allocator = temp;
        for search_parts {
            array_add(*search_part_char_counts, count_utf8_chars(it));
        }

        max_time_of_last_activation: Apollo_Time;

        current_thing: *void = null;
        if #complete panel.view.kind == {
            case .DOCUMENT;          current_thing = panel.view._document.document;
            case .DIRECTORY_LISTER;  current_thing = panel.view._directory_lister.directory_lister;
        }

        for * editor.documents {
            document_name := get_document_name(editor, it); // TODO(jt): @Speed The name deduplication is quadratic!

            found, found_indices := line_search(document_name, search_parts, smartcase,, temp);
            if found {
                // Select the most recent document, except the one pointed to by the currently active panel.
                if it != current_thing && it.time_of_last_activation > max_time_of_last_activation {
                    max_time_of_last_activation = it.time_of_last_activation;
                    mp.item_index = mp.items.count;
                }

                s := "";
                if document_name.count {
                    s = arena_push_string(mp.items_arena, document_name);
                }

                item := array_add(*mp.items);
                item.text = s;
                
                for fi, fi_index: found_indices {
                    x0 := count_utf8_chars(String.slice(document_name, 0, fi));
                    x1 := x0 + search_part_char_counts[fi_index];
                    inline_array_maybe_add(*item.highlights, { x0, x1 });
                }

                userdata := arena_push(mp.items_arena, Switch_View_Item_Userdata);
                userdata.kind = .DOCUMENT;
                userdata.pointer = it;

                item.userdata = userdata;
            }
        }

        for * editor.directory_listers {
            directory_name := get_directory_lister_name(editor, it); // TODO(jt): @Speed The name deduplication is quadratic!

            found, found_indices := line_search(directory_name, search_parts, smartcase,, temp);
            if found {
                // Select the most recent directory lister, except the one pointed to by the currently active panel.
                if it != current_thing && it.time_of_last_activation > max_time_of_last_activation {
                    max_time_of_last_activation = it.time_of_last_activation;
                    mp.item_index = mp.items.count;
                }

                s := "";
                if directory_name.count {
                    s = arena_push_string(mp.items_arena, directory_name);
                }


                item := array_add(*mp.items);
                item.text = s;

                for fi, fi_index: found_indices {
                    x0 := count_utf8_chars(String.slice(directory_name, 0, fi));
                    x1 := x0 + search_part_char_counts[fi_index];
                    inline_array_maybe_add(*item.highlights, { x0, x1 });
                }

                userdata := arena_push(mp.items_arena, Switch_View_Item_Userdata);
                userdata.kind = .DIRECTORY_LISTER;
                userdata.pointer = it;

                item.userdata = userdata;
            }
        }

        mp.item_index = clamp(mp.item_index, 0, mp.items.count - 1);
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
    mp := *editor.mini_panel;
    sanity_assert(mp.open);
    if !mp.open {
        return false;
    }

    if mp.items.count == 1 {
        text_buffer_delete_all(*mp.buffer, *mp.cursors);
        text_buffer_insert(*mp.buffer, *mp.cursors, mp.items[0].text);

        return true;
    } else if mp.items.count > 1 {
        text_buffer_delete_all(*mp.buffer, *mp.cursors);
        text_buffer_insert(*mp.buffer, *mp.cursors, mp.items[mp.item_index].text);

        return true;
    }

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

        userdata: *Switch_View_Item_Userdata = mp.items[mp.item_index].userdata;
        if #complete userdata.kind == {
            case .DOCUMENT; {
                document: *Document = userdata.pointer;
                panel_set_document(panel, editor, document);
            }
            case .DIRECTORY_LISTER; {
                directory_lister: *Directory_Lister = userdata.pointer;
                panel_set_directory_lister(panel, editor, directory_lister);
            }
        }

        recenter_panel(panel, editor, input, force_center = true, skip_interpolation = true);
    }

    close_mini_panel(editor, platform, input);
    return false;
}

cancel :: (editor: *Editor, platform: Platform, input: Input) {
    close_mini_panel(editor, platform, input);
}
