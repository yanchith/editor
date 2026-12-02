modal_interaction_rename_or_copy_file_procs: Modal_Interaction_Procs = {
    get_action_text,
    init,
    handle_event,
    advance,
    cancel,
};

Modal_Interaction_Rename_Or_Copy_File_Params :: struct {
    mode: enum { RENAME; COPY; };
    file_to_rename_or_copy: string;
}

Modal_Interaction_Rename_Or_Copy_File_Mode :: enum u64 {
    RENAME;
    COPY;
}

#scope_file

get_action_text :: (editor: *Editor, platform: Platform, input: Input) -> /* Static */ string {
    mi := *editor.modal_interaction;
    sanity_assert(mi.open);
    if !mi.open {
        return "";
    }

    params: *Modal_Interaction_Rename_Or_Copy_File_Params = mi.userdata;

    if #complete params.mode == {
        case .RENAME;  return "Rename: ";
        case .COPY;    return "Copy: ";
    }
}

init :: (editor: *Editor, platform: Platform, input: Input, _params: *void) {
    mi := *editor.modal_interaction;
    sanity_assert(mi.open);
    if !mi.open {
        return;
    }

    params: *Modal_Interaction_Rename_Or_Copy_File_Params = _params;
    
    mi.userdata = _params;
    text_buffer_insert(*mi.buffer, *mi.cursors, params.file_to_rename_or_copy);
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
    
    if panel.view.kind != .DIRECTORY_LISTER {
        return;
    }
    
    params: *Modal_Interaction_Rename_Or_Copy_File_Params = mi.userdata;
    new_path := text_buffer_make_view_for_line(mi.buffer, 0,, temp);

    success: bool;
    
    if params.mode == {
        case .RENAME;  success = platform.rename_file(params.file_to_rename_or_copy, new_path);
        case .COPY;    success = platform.copy_file(params.file_to_rename_or_copy, new_path);
    }
    
    if success {
        if params.mode == .RENAME {
            for * editor.documents {
                if it.backing_directory_path == params.file_to_rename_or_copy {
                    it.backing_directory_path = arena_push_string(it.arena, new_path);
                }
                
                if it.backing_file_path == params.file_to_rename_or_copy {
                    it.backing_file_path = arena_push_string(it.arena, new_path);
                }
            }
            
            for * editor.directory_listers {
                if it.backing_directory_path == params.file_to_rename_or_copy {
                    it.backing_directory_path = arena_push_string(it.arena, new_path);
                }
            }
        }
    } else {
        editor_log(editor, "Failed to % file", ifx params.mode == .RENAME then "rename" else "copy");
    }

    refresh_directory_lister(platform, panel.view._directory_lister.directory_lister);

    close_modal_interaction(editor, platform, input);
}

cancel :: (editor: *Editor, platform: Platform, input: Input) {
    close_modal_interaction(editor, platform, input);
}
