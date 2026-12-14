mini_panel_open_file_procs: Mini_Panel_Procs = {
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

Open_File_Item_Userdata :: struct {
    full_file_path: string;
    file_is_directory: bool; // TODO(jt): Use this to highlight directories. (Currently unused.)
}

get_action_text :: (editor: *Editor, platform: Platform, input: Input) -> /* Temporary_Storage */ string {
    return tprint("%  Open file: ", temp_right_pad(tprint("%", editor.mini_panel.items.count), 4));
}

can_select_text_line :: (editor: *Editor, platform: Platform, input: Input) -> bool {
    return true;
}

init :: (editor: *Editor, platform: Platform, input: Input) {
    panel := get_panel_for_active_view(editor);
    sanity_assert(panel != null);
    if !panel {
        return;
    }

    starting_path: string;
    if panel.view.kind == {
        case .DOCUMENT; {
            view := *panel.view._document;
            document := view.document;

            if document.backing_directory_path.count {
                sanity_assert(!String.ends_with(document.backing_directory_path, "/"));
                starting_path = tprint("%/", document.backing_directory_path);
            }
        }
        case .DIRECTORY_LISTER; {
            view := *panel.view._directory_lister;
            directory_lister := view.directory_lister;

            if directory_lister.backing_directory_path.count {
                sanity_assert(!String.ends_with(directory_lister.backing_directory_path, "/"));
                starting_path = tprint("%/", directory_lister.backing_directory_path);
            }
        }
    }

    if starting_path.count == 0 {
        success, path := platform.get_absolute_path(".",, temp);
        if success {
            String.path_overwrite_separators(path, "/");
            if !String.ends_with(path, "/") {
                path = tprint("%/", path);
            }

            starting_path = path;
        }
    }

    mp := *editor.mini_panel;

    text_buffer_insert(*mp.buffer, *mp.cursors, starting_path);
}

update :: (editor: *Editor, platform: Platform, input: Input, buffer_changed: bool, selected_item_changed: bool) {
    ProfileZone("mini_panel_open_file_update_proc");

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

        path_text := text_buffer_make_view_for_line(mp.buffer, 0,, temp);
        path_text_char_count := mp.buffer.line_chars[0];

        path_prefix, _, _, filename := String.path_decomp(path_text);
        path_prefix = String.trim_right(path_prefix, "/");

        filename_parts, smartcase := line_search_prepare_parts(filename,, temp);
        filename_part_char_counts: [..] s64;
        filename_part_char_counts.allocator = temp;
        for filename_parts {
            array_add(*filename_part_char_counts, count_utf8_chars(it));
        }

        if String.ends_with(path_text, "/") || filename == "." {
            self_dir := array_add(*mp.items);
            self_dir.text = ".";
            inline_array_maybe_add(*self_dir.highlights, { 0, filename.count });

            userdata := arena_push(mp.items_arena, Open_File_Item_Userdata);
            userdata.full_file_path = path_prefix;
            userdata.file_is_directory = true;

            self_dir.userdata = userdata;
        }

        if String.ends_with(path_text, "/") || filename == "." || filename == ".." {
            success, _full_file_path := platform.get_absolute_path(tprint("%/..", path_prefix),, temp);
            if success {
                // TODO(jt): @Cleanup We do additional manual copy into our arena here, because MEMORY_DEBUGGER otherwise
                // flags this as 'an allocation for an address that the memory debugging system thought was still live'.
                // See :MemoryDebuggerVsArenas.
                full_file_path := arena_push_string(mp.items_arena, _full_file_path);

                parent_dir := array_add(*mp.items);
                parent_dir.text = "..";
                inline_array_maybe_add(*parent_dir.highlights, { 0, filename.count });

                userdata := arena_push(mp.items_arena, Open_File_Item_Userdata);
                userdata.full_file_path = full_file_path;
                userdata.file_is_directory = true;

                parent_dir.userdata = userdata;
            }
        }

        file_list := platform.list_directory(path_prefix, recursive = false, list_files = true, list_directories = true, ignore_directories = [],, temp);
        for file_list {
            found, found_indices := line_search(it.name, filename_parts, smartcase,, temp);
            if found {
                s := "";
                if it.name.count {
                    s = arena_push_string(mp.items_arena, it.name);
                }


                item := array_add(*mp.items);
                item.text = s;

                for fi, fi_index: found_indices {
                    x0 := count_utf8_chars(String.slice(it.name, 0, fi));
                    x1 := x0 + filename_part_char_counts[fi_index];
                    inline_array_maybe_add(*item.highlights, { x0, x1 });
                }
                
                item.userdata = null;

                if it.absolute_path.count {
                    full_file_path := arena_push_string(mp.items_arena, it.absolute_path);

                    userdata := arena_push(mp.items_arena, Open_File_Item_Userdata);
                    userdata.full_file_path = full_file_path;
                    userdata.file_is_directory = it.is_directory;

                    item.userdata = userdata;
                }
            }
        }

        mp.item_index = clamp(mp.item_index, -1, mp.items.count - 1);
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
        last_byte := gb[gb.count - 1];
        if last_byte == "/" {
            buffer_text := text_buffer_make_view_for_line(mp.buffer, 0, force_allocate = true,, temp);
            buffer_text.count -= 1; // The trailing '/', so that path_strip_filename can treat the last part as a filename.

            dir_path := String.path_strip_filename(buffer_text);

            text_buffer_delete_all(*mp.buffer, *mp.cursors);
            text_buffer_insert(*mp.buffer, *mp.cursors, dir_path);
        } else {
            text_buffer_delete_backward(*mp.buffer, *mp.cursors, 1);
        }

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

    item_index := -1;
    if mp.items.count {
        if mp.item_index >= 0 {
            item_index = mp.item_index;
        } else if mp.items.count == 1 { // If we have the editable text line selected, and there is only one item.
            item_index = 0;
        }
    }

    if item_index >= 0 {
        userdata: *Open_File_Item_Userdata = mp.items[item_index].userdata;
        if userdata.full_file_path.count {
            completion_text := String.path_filename(mp.items[item_index].text);
            buffer_text := text_buffer_make_view_for_line(mp.buffer, 0, force_allocate = true,, temp);
            buffer_path, _, _, buffer_filename := String.path_decomp(buffer_text);

            completion_filename := String.path_filename(completion_text);

            recomposed_path := tprint("%%", buffer_path, completion_filename);

            text_buffer_delete_all(*mp.buffer, *mp.cursors);
            text_buffer_insert(*mp.buffer, *mp.cursors, recomposed_path);

            if platform.file_is_directory(recomposed_path) {
                text_buffer_insert(*mp.buffer, *mp.cursors, "/");
                mp.item_index = 0; // So that we always point to self (.) in the newly opened directory.
            }

            return true;
        }
    }

    return false;
}

confirm :: (editor: *Editor, platform: Platform, input: Input) -> buffer_changed: bool {
    mp := *editor.mini_panel;
    sanity_assert(mp.open);
    if !mp.open {
        return false;
    }

    file_path: string;
    if mp.item_index == -1 {
        file_path = text_buffer_make_view_for_line(mp.buffer, 0,, temp);
    } else if mp.items.count {
        userdata: *Open_File_Item_Userdata = mp.items[mp.item_index].userdata;
        file_path = userdata.full_file_path;
    }

    open_file(editor, platform, input, file_path);

    close_mini_panel(editor, platform, input);

    return false;
}

cancel :: (editor: *Editor, platform: Platform, input: Input) {
    close_mini_panel(editor, platform, input);
}
