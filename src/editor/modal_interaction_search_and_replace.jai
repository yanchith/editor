modal_interaction_search_and_replace_procs: Modal_Interaction_Procs = {
    get_action_text,
    init,
    handle_event,
    advance,
    cancel,
};

#scope_file

Search_And_Replace_Userdata :: struct {
    // Everything in here is valid when zero-initialized, but the key map will want its allocator set!

    state: State;

    smartcase_search: bool;
    smartcase_replace: bool;
    
    input_to_search: string;
    input_to_replace_with: string;

    replacing_key_map: Key_Map(Action);

    found_count:     s64;
    replaced_count:  s64;

    State :: enum {
        INPUT_TO_SEARCH       :: 0;
        INPUT_TO_REPLACE_WITH :: 1;
        REPLACING             :: 2;
    }

    Action :: enum {
        NONE;

        REPLACE;
        PREVIOUS;
        NEXT;
        CANCEL;
    }
}

get_action_text :: (editor: *Editor, platform: Platform, input: Input) -> /* Temporary_Storage or Static */ string {
    mi := *editor.modal_interaction;
    sanity_assert(mi.open);
    if !mi.open {
        return "";
    }

    userdata: *Search_And_Replace_Userdata = mi.userdata;
    if #complete userdata.state == {
        case .INPUT_TO_SEARCH;        return "Text to replace: ";
        case .INPUT_TO_REPLACE_WITH;  return tprint("Replace '%' with: ", userdata.input_to_search);
        case .REPLACING;              return tprint("Replacing '%' with '%' (y: replace and next, p: previous, n: next, q: quit)",
                                                    userdata.input_to_search,
                                                    userdata.input_to_replace_with);
    }
}

init :: (editor: *Editor, platform: Platform, input: Input, params: *void) {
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
    
    view := *panel.view._document;
    if view.document.flags & .READONLY {
        editor_log(editor, "Document is read-only");
        close_modal_interaction(editor, platform, input);
        return;
    }

    userdata := arena_push(mi.arena, Search_And_Replace_Userdata);
    userdata.replacing_key_map.allocator = arena_allocator(mi.arena);
    key_map_reserve(*userdata.replacing_key_map, 8);

    key_map_add(*userdata.replacing_key_map, "y",   .REPLACE);
    key_map_add(*userdata.replacing_key_map, "p",   .PREVIOUS);
    key_map_add(*userdata.replacing_key_map, "n",   .NEXT);
    key_map_add(*userdata.replacing_key_map, "q",   .CANCEL);
    
    // Inherit cancel from modal interaction keymap
    for mi.key_map.registered {
        if it.action == .CANCEL_OR_STOP_SELECTING {
            key_map_add(*userdata.replacing_key_map, it.shortcut, .CANCEL);
        }
    }

    mi.userdata = userdata;
}

handle_event :: (editor: *Editor, event: Input_Event, platform: Platform, input: Input) -> handled: bool {
    mi := *editor.modal_interaction;
    sanity_assert(mi.open);
    if !mi.open {
        return false;
    }

    panel := get_panel_for_active_view(editor);
    sanity_assert(panel != null);
    if !panel {
        return false;
    }

    if panel.view.kind != .DOCUMENT {
        return false;
    }

    view := *panel.view._document;
    document := view.document;

    userdata: *Search_And_Replace_Userdata = mi.userdata;
    if #complete userdata.state == {
        case .INPUT_TO_SEARCH;        return false;
        case .INPUT_TO_REPLACE_WITH;  return false;
        case .REPLACING; {
            sanity_assert(panel.highlights.count > 0);

            _, action := key_map_input(*userdata.replacing_key_map, event);
            if action == {
                case .REPLACE; #through;
                case .NEXT; {
                    if action == .REPLACE {
                        // The document can become readonly any frame, even if we already entered the modal interaction.
                        document.flags |= .MODIFY_ATTEMPT_THIS_FRAME;
                        if !(document.flags & .READONLY) {
                            document.flags |= .MODIFIED_THIS_FRAME;
                            document.flags |= .MODIFIED;
                            
                            highlight := panel.highlights[panel.highlight_index];
                            x0 := highlight.x0;
                            x1 := highlight.x1;
                            y  := highlight.y;
                            
                            // If we ever do anything that changes the buffer while the
                            // search&replace is open, these cursors will not be valid anymore
                            // and we need to somehow handle that. At the moment I am writing
                            // this, nothing like that exists in the editor.
                            view.cursors.c0 = { x0, y };
                            view.cursors.c1 = { x1, y };
                            
                            new_text := userdata.input_to_replace_with;
                            if userdata.smartcase_replace {
                                old_text := text_buffer_make_view_for_interval(document.buffer, view.cursors.c0, view.cursors.c1,, temp);
                                new_text = make_smartcase_replace_text(old_text, userdata.input_to_replace_with,, temp);
                            }
                            
                            text_buffer_insert(*document.buffer, *view.cursors, new_text, .NONE);
                            
                            // Instead of advancing the index we contract the array.
                            array_ordered_remove_by_index(*panel.highlights, panel.highlight_index);
                            
                            //
                            // If there are additional highlights on the same line, we need to
                            // adjust them based on the lengths of the text we removed and added:
                            //
                            remove_count := count_utf8_chars(userdata.input_to_search);
                            insert_count := count_utf8_chars(userdata.input_to_replace_with);
                            if remove_count != insert_count {
                                delta := insert_count - remove_count;
                                
                                index := panel.highlight_index;
                                while index < panel.highlights.count {
                                    highlight := *panel.highlights[index];
                                    if highlight.y > y {
                                        break;
                                    }
                                    
                                    highlight.x0 += delta;
                                    highlight.x1 += delta;
                                    
                                    index += 1;
                                }
                            }
                            
                            userdata.replaced_count += 1;
                        }
                    } else if action == .NEXT {
                        panel.highlight_index += 1;
                    }

                    if panel.highlight_index >= panel.highlights.count {
                        array_reset_keeping_memory(*panel.highlights);
                        panel.highlight_index = -1;

                        editor_log(editor, "Done! Replaced %/% matches", userdata.replaced_count, userdata.found_count);
                        close_modal_interaction(editor, platform, input);
                    } else {
                        highlight := panel.highlights[panel.highlight_index];
                        x := highlight.x0;
                        y := highlight.y;

                        text_buffer_move_to(view.document.buffer, *view.cursors, x, y, false);
                        view.flags |= .CLAMP_SCROLL_TO_CURSOR;
                        view.flags |= .RECEIVED_INDIRECT_KEYBOARD_INTERACTION;
                    }
                }

                case .PREVIOUS; {
                    if panel.highlight_index > 0 {
                        panel.highlight_index -= 1;

                        highlight := panel.highlights[panel.highlight_index];
                        x := highlight.x0;
                        y := highlight.y;

                        text_buffer_move_to(view.document.buffer, *view.cursors, x, y, false);
                        view.flags |= .CLAMP_SCROLL_TO_CURSOR;
                        view.flags |= .RECEIVED_INDIRECT_KEYBOARD_INTERACTION;
                    }
                }

                case .CANCEL; {
                    array_reset_keeping_memory(*panel.highlights);
                    panel.highlight_index = -1;

                    editor_log(editor, "Cancel! Replaced %/% matches", userdata.replaced_count, userdata.found_count);
                    close_modal_interaction(editor, platform, input);
                }
            }

            return true;
        }
    }
}

advance :: (editor: *Editor, platform: Platform, input: Input) {
    ProfileZone("modal_interaction_search_and_replace_advance_proc");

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

    // Search and replace only works for DOCUMENT views.
    if panel.view.kind != .DOCUMENT {
        return;
    }

    view := *panel.view._document;

    userdata: *Search_And_Replace_Userdata = mi.userdata;
    if #complete userdata.state == {
        case .INPUT_TO_SEARCH; {
            input_to_search := text_buffer_make_view_for_line(mi.buffer, 0, force_allocate = true,, arena_allocator(mi.arena));
            text_buffer_delete_all(*mi.buffer, *mi.cursors);
            
            userdata.smartcase_search = should_do_smartcase(input_to_search);
            userdata.input_to_search = input_to_search;

            userdata.state = .INPUT_TO_REPLACE_WITH;
        }
        case .INPUT_TO_REPLACE_WITH; {
            input_to_replace_with := text_buffer_make_view_for_line(mi.buffer, 0, force_allocate = true,, arena_allocator(mi.arena));
            text_buffer_delete_all(*mi.buffer, *mi.cursors);
            
            userdata.smartcase_replace = userdata.smartcase_search && should_do_smartcase(input_to_replace_with);
            userdata.input_to_replace_with = input_to_replace_with;

            document := view.document;

            array_reset_keeping_memory(*panel.highlights);
            panel.highlight_index = -1;

            old_cursor_y := view.cursors.c0.y;
            new_highlight_index := -1;

            search_text := userdata.input_to_search;
            search_text_char_count := ifx document.buffer.binary_mode then search_text.count else count_utf8_chars(search_text);

            // TODO(jt): @Speed This loop causes us to miss frames above 4MB buffers. It is serviceable
            // up to about 64MB, but this definitely needs to be faster. An easy win would be
            // fan-out & collect threading, but we should also SIMD find_index_from_left_nocase.
            for :text_buffer_temp_lines line_text, line_index: document.buffer {
                // This is number of bytes if we are in binary mode, otherwise number of characters.
                processed_chars: s64 = 0;

                found_index: s64;
                if userdata.smartcase_search {
                    found_index = find_index_from_left_nocase(line_text, search_text);
                } else {
                    found_index = String.find_index_from_left(line_text, search_text);
                }

                while found_index != -1 && line_text.count {
                    x0 := processed_chars + found_index;
                    if !document.buffer.binary_mode {
                        x0 = processed_chars + count_utf8_chars(String.slice(line_text, 0, found_index));
                    }
                    x1 := x0 + search_text_char_count;
                    y  := line_index;

                    highlight_index := panel.highlights.count;

                    highlight := array_add(*panel.highlights);
                    highlight.x0 = x0;
                    highlight.x1 = x1;
                    highlight.y  = line_index;

                    if new_highlight_index == -1 && line_index >= old_cursor_y {
                        new_highlight_index = highlight_index;
                    }

                    if document.buffer.binary_mode {
                        processed_chars += found_index + search_text.count;
                    } else {
                        processed_chars += count_utf8_chars(String.slice(line_text, 0, found_index + search_text.count));
                    }
                    advance(*line_text, found_index + search_text.count);

                    if userdata.smartcase_search {
                        found_index = find_index_from_left_nocase(line_text, search_text);
                    } else {
                        found_index = String.find_index_from_left(line_text, search_text);
                    }
                }
            }

            if new_highlight_index != -1 {
                panel.highlight_index = new_highlight_index;

                highlight := panel.highlights[new_highlight_index];
                x := highlight.x0;
                y := highlight.y;

                text_buffer_move_to(document.buffer, *view.cursors, x, y, false);

                view.flags |= .CLAMP_SCROLL_TO_CURSOR;
                view.flags |= .RECEIVED_INDIRECT_KEYBOARD_INTERACTION;
            }

            if panel.highlights.count && new_highlight_index != -1 {
                userdata.state = .REPLACING;

                userdata.found_count = panel.highlights.count;
                userdata.replaced_count = 0;
            } else {
                array_reset_keeping_memory(*panel.highlights);
                panel.highlight_index = -1;

                // We don't trigger if we have matches prior to the cursor. This can be revisited.
                editor_log(editor, "No matches found below cursor");
                close_modal_interaction(editor, platform, input);
            }
        }
        case .REPLACING; assert(false);
    }
}

cancel :: (editor: *Editor, platform: Platform, input: Input) {
    panel := get_panel_for_active_view(editor);
    sanity_assert(panel != null);
    if !panel {
        return;
    }

    array_reset_keeping_memory(*panel.highlights);
    panel.highlight_index = -1;

    close_modal_interaction(editor, platform, input);
}

should_do_smartcase :: (text: string) -> bool {
    smartcase := true;
    // TODO(jt): Do unicode based smartcase detection.
    for byte: text {
        if byte >= #char "A" && byte <= #char "Z" {
            smartcase = false;
            break;
        }
    }
    
    return smartcase;
}

make_smartcase_replace_text :: (original: string, _replace_with: string) -> /* context.allocator */ string {
    // hello_world -> hello_my_friends
    // Hello_World -> Hello_My_Friends
    // HELLO_WORLD -> HELLO_MY_FRIENDS
    
    sanity_assert(original.count > 0);
    if original.count == 0 {
        return _replace_with;
    }
    
    // Detect style based on first word of the original text:
    first_word_stop_index := String.find_index_of_any_from_left(original, "\t\r\n -_");
    if first_word_stop_index == -1 {
        first_word_stop_index = original.count;
    }

    first_word := String.trim(String.slice(original, 0, first_word_stop_index));
    
    style: enum { LOWER_CASE; UPPER_CASE; ADA_CASE; } = .LOWER_CASE;
    if first_word.count {
        // TODO(jt): Do unicode version of is_upper.
        if is_upper(first_word[0]) {
            style = .UPPER_CASE;
        }
        
        for slice(first_word, 1) {
            if style == .UPPER_CASE && !is_upper(it) {
                style = .ADA_CASE;
            }
        }
    }
    
    replace_with := copy_string(_replace_with); // context.allocator
    is_inside_word := false;
    for * replace_with {
        was_inside_word := is_inside_word;
        is_inside_word = is_alpha(it.*) || is_digit(it.*);
        
        if is_inside_word {
            if style == {
                case .LOWER_CASE;  it.* = to_lower(it.*);
                case .UPPER_CASE;  it.* = to_upper(it.*);
                case .ADA_CASE;    if !was_inside_word then it.* = to_upper(it.*);
            }
        }
    }

    return replace_with;
}