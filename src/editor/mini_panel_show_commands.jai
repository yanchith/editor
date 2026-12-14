mini_panel_show_commands_procs: Mini_Panel_Procs = {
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

PANEL_ACTION_NAMES   :: #run enum_names(Panel_Action);
PANEL_ACTIONS_VALUES :: #run enum_values_as_s64(Panel_Action);

DOCUMENT_ACTION_NAMES  :: #run enum_names(Document_Action);
DOCUMENT_ACTION_VALUES :: #run enum_values_as_s64(Document_Action);

COMPILATION_ACTION_NAMES  :: #run enum_names(Compilation_Action);
COMPILATION_ACTION_VALUES :: #run enum_values_as_s64(Compilation_Action);

DIRECTORY_LISTER_ACTION_NAMES  :: #run enum_names(Directory_Lister_Action);
DIRECTORY_LISTER_ACTION_VALUES :: #run enum_values_as_s64(Directory_Lister_Action);

Show_Commands_Item_Userdata :: struct {
    kind:  enum { UNINITIALIZED; PANEL; DOCUMENT; COMPILATION; DIRECTORY_LISTER; };
    value: s64;
}

get_action_text :: (editor: *Editor, platform: Platform, input: Input) -> /* Temporary_Storage */ string {
    panel := get_panel_for_active_view(editor);
    sanity_assert(panel != null);
    if !panel {
        return tprint("% Commands: ", temp_right_pad(tprint("%", editor.mini_panel.items.count), 4));
    }

    template: string;
    if #complete panel.view.kind == {
        case .DOCUMENT; {
            if panel.view._document.document.kind == .COMPILATION {
                template = "% Commands for *compilation*: ";
            } else {
                template = "% Commands for document: ";
            }
        }

        case .DIRECTORY_LISTER;  template = "% Commands for directory lister: ";
    }

    return tprint(template, temp_right_pad(tprint("%", editor.mini_panel.items.count), 4));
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

        actions_to_search_names: [..] string;
        actions_to_search_names.allocator = temp;

        actions_to_search_values: [..] s64;
        actions_to_search_values.allocator = temp;

        array_reserve(*actions_to_search_names, PANEL_ACTION_NAMES.count);
        array_reserve(*actions_to_search_values, PANEL_ACTION_NAMES.count);
        for PANEL_ACTION_NAMES {
            if it != "NONE" {
                key_map := *editor.panel_key_map;
                action  := PANEL_ACTIONS_VALUES[it_index];

                action_text := build_action_text(action, it, key_map);
                array_add(*actions_to_search_names, action_text);
                array_add(*actions_to_search_values, action);
            }
        }
        assert(actions_to_search_names.count == actions_to_search_values.count);

        panel_actions_low:  s64 = 0;
        panel_actions_high: s64 = actions_to_search_names.count;

        document_actions_low:  s64 = actions_to_search_names.count;
        document_actions_high: s64 = actions_to_search_names.count;

        compilation_actions_low:  s64 = actions_to_search_names.count;
        compilation_actions_high: s64 = actions_to_search_names.count;

        directory_lister_actions_low:  s64 = actions_to_search_names.count;
        directory_lister_actions_high: s64 = actions_to_search_names.count;

        if panel.view.kind == {
            case .DOCUMENT; {
                if panel.view._document.document.kind == .COMPILATION {
                    array_reserve(*actions_to_search_names, actions_to_search_names.count + COMPILATION_ACTION_NAMES.count);
                    array_reserve(*actions_to_search_values, actions_to_search_values.count + COMPILATION_ACTION_NAMES.count);
                    for COMPILATION_ACTION_NAMES {
                        if it != "NONE" {
                            key_map := *editor.compilation_key_map;
                            action  := COMPILATION_ACTION_VALUES[it_index];

                            action_text := build_action_text(action, it, key_map);
                            array_add(*actions_to_search_names, action_text);
                            array_add(*actions_to_search_values, action);
                        }
                    }
                    assert(actions_to_search_names.count == actions_to_search_values.count);

                    compilation_actions_high = actions_to_search_names.count;
                } else {
                    array_reserve(*actions_to_search_names, actions_to_search_names.count + DOCUMENT_ACTION_NAMES.count);
                    array_reserve(*actions_to_search_values, actions_to_search_values.count + DOCUMENT_ACTION_NAMES.count);
                    for DOCUMENT_ACTION_NAMES {
                        if it != "NONE" {
                            key_map := *editor.document_key_map;
                            action  := DOCUMENT_ACTION_VALUES[it_index];

                            action_text := build_action_text(action, it, key_map);
                            array_add(*actions_to_search_names, action_text);
                            array_add(*actions_to_search_values, action);
                        }
                    }
                    assert(actions_to_search_names.count == actions_to_search_values.count);

                    document_actions_high = actions_to_search_names.count;
                }
            }
            case .DIRECTORY_LISTER; {
                array_reserve(*actions_to_search_names, actions_to_search_names.count + DIRECTORY_LISTER_ACTION_NAMES.count);
                array_reserve(*actions_to_search_values, actions_to_search_values.count + DIRECTORY_LISTER_ACTION_NAMES.count);
                for DIRECTORY_LISTER_ACTION_NAMES {
                    if it != "NONE" {
                        key_map := *editor.directory_lister_key_map;
                        action  := DIRECTORY_LISTER_ACTION_VALUES[it_index];

                        action_text := build_action_text(action, it, key_map);
                        array_add(*actions_to_search_names, action_text);
                        array_add(*actions_to_search_values, action);
                    }
                }
                assert(actions_to_search_names.count == actions_to_search_values.count);

                directory_lister_actions_high = actions_to_search_names.count;
            }
        }

        for actions_to_search_names {
            found, found_indices := line_search(it, search_parts, smartcase,, temp);
            if found {
                s := arena_push_string(mp.items_arena, it);

                item := array_add(*mp.items);
                item.text = s;

                for fi, fi_index: found_indices {
                    x0 := count_utf8_chars(String.slice(it, 0, fi));
                    x1 := x0 + search_part_char_counts[fi_index];
                    inline_array_maybe_add(*item.highlights, { x0, x1 });
                }

                userdata := arena_push(mp.items_arena, Show_Commands_Item_Userdata);
                userdata.kind = .UNINITIALIZED;
                userdata.value = actions_to_search_values[it_index];

                if it_index >= panel_actions_low && it_index < panel_actions_high {
                    userdata.kind = .PANEL;
                } else if it_index >= document_actions_low && it_index < document_actions_high {
                    userdata.kind = .DOCUMENT;
                } else if it_index >= compilation_actions_low && it_index < compilation_actions_high {
                    userdata.kind = .COMPILATION;
                } else if it_index >= directory_lister_actions_low && it_index < directory_lister_actions_high {
                    userdata.kind = .DIRECTORY_LISTER;
                }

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

        // IMPORTANT! Because actions can open the mini panel, we have to close it before we
        // execute. However, this means we release all arenas etc., so if there is something we
        // need, we need to make a copy now.
        userdata_pointer: *Show_Commands_Item_Userdata = mp.items[mp.item_index].userdata;
        userdata := userdata_pointer.*;

        close_mini_panel(editor, platform, input);

        if #complete userdata.kind == {
            case .UNINITIALIZED;  sanity_assert(false);

            case .PANEL; {
                action := cast(Panel_Action, userdata.value);
                execute_panel_action(editor, platform, input, panel, action, false);
            }

            case .DOCUMENT; {
                sanity_assert(panel.view.kind == .DOCUMENT);
                view := *panel.view._document;
                document := view.document;

                sanity_assert(document.kind != .COMPILATION);
                action := cast(Document_Action, userdata.value);
                execute_document_action(editor, platform, input, panel, view, document, action, false);
            }

            case .COMPILATION; {
                sanity_assert(panel.view.kind == .DOCUMENT);
                view := *panel.view._document;
                document := view.document;

                sanity_assert(document.kind == .COMPILATION);
                action := cast(Compilation_Action, userdata.value);
                execute_compilation_action(editor, platform, input, panel, view, document, action, false);
            }

            case .DIRECTORY_LISTER; {
                action := cast(Directory_Lister_Action, userdata.value);

                sanity_assert(panel.view.kind == .DIRECTORY_LISTER);
                view := *panel.view._directory_lister;
                directory_lister := view.directory_lister;

                execute_directory_lister_action(editor, platform, input, panel, view, directory_lister, action);
            }
        }
    } else {
        close_mini_panel(editor, platform, input);
    }

    return false;
}

cancel :: (editor: *Editor, platform: Platform, input: Input) {
    close_mini_panel(editor, platform, input);
}

build_action_text :: (action: s64, action_name: string, key_map: Key_Map) -> /* Temporary_Storage */ string {
    sb: String_Builder;
    sb.allocator = temp;

    action_padded := temp_right_pad(action_name, 40);
    String.to_lower_in_place(action_padded);

    append(*sb, action_padded);

    first := true;
    for key_map.registered {
        if cast(s64, it.action) == action {
            if !first {
                append(*sb, ", ");
            }
            shortcut_print_to_builder(it.shortcut, *sb);
            first = false;
        }
    }

    return builder_to_string(*sb,, temp);
}