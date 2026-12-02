modal_interaction_make_directory_procs: Modal_Interaction_Procs = {
    get_action_text,
    init,
    handle_event,
    advance,
    cancel,
};

#scope_file

get_action_text :: (editor: *Editor, platform: Platform, input: Input) -> /* Temporary_Storage or Static */ string {
    return "Make directory: ";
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
    
    if panel.view.kind != .DIRECTORY_LISTER {
        return;
    }
    
    view := panel.view._directory_lister;

    directory_name := text_buffer_make_view_for_line(mi.buffer, 0,, temp);
    directory_path := String.path_join(view.directory_lister.backing_directory_path, directory_name, separator = "/",, temp);
    
    if !platform.make_directory(directory_path) {
        editor_log(editor, "Failed to make directory");
    }
    
    refresh_directory_lister(platform, view.directory_lister);

    close_modal_interaction(editor, platform, input);
}

cancel :: (editor: *Editor, platform: Platform, input: Input) {
    close_modal_interaction(editor, platform, input);
}
