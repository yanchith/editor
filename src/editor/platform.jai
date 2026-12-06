File_Info :: struct {
    name: string;
    absolute_path: string;
    size: s64;

    modification_time: Apollo_Time;

    is_symlink:   bool;
    is_directory: bool;
}

Exit_Type :: enum s32 {
    UNSTARTED;
    STILL_RUNNING;
    FAILED_TO_LAUNCH;
    EXITED;
    SIGNALED;
}

Platform :: struct {
    page_size:                       s64;
    mem_reserve:                     (size: s64) -> *void;
    mem_release:                     (pointer: *void, size: s64);
    mem_commit:                      (pointer: *void, size: s64) -> bool;
    mem_decommit:                    (pointer: *void, size: s64);

    get_current_time_monotonic:      () -> Apollo_Time;
    
    set_search_path:                 (search_path: string);

                    
    // TODO(jt): Make a long-running process version of run_in_process.
    // 
    // In addition of not having to roundtrip through the interpreter, run_through_os_shell is also
    // a work-around for missing arg quoting in modules/Process on Unix. Ripgrep would require double quoting,
    // but only if we ran it via bash.
    run_in_process:                  (args: string, working_directory: string, run_through_os_shell: bool) -> exit_code: s32, exit_type: Exit_Type, output: string, error: string;

    get_absolute_path:               (path: string) -> success: bool, string;

    // These file ops work also on directories.
    file_exists:                     (path: string) -> bool;
    file_is_directory:               (path: string) -> bool;
    file_modification_time_and_size: (path: string) -> success: bool, Apollo_Time, s64;
    rename_file:                     (old_path: string, new_path: string) -> success: bool;
    copy_file:                       (old_path: string, new_path: string) -> success: bool;
    
    // These file ops do not work on directories.
    read_file:                       (path: string) -> success: bool, [] u8;
    write_file:                      (path: string, data: [] u8) -> success: bool;
    delete_file:                     (path: string) -> success: bool;

    make_directory:                  (path: string) -> success: bool;
    delete_directory:                (path: string) -> success: bool;
    list_directory:                  (path: string, recursive: bool, list_files: bool, list_directories: bool, ignore_directories: [] string) -> [] File_Info;
    watch_directory:                 (path: string) -> success: bool;
    unwatch_directory:               (path: string);

    get_clipboard_text:              () -> string;
    set_clipboard_text:              (text: string);
    
    show_confirm_dialog:             (title: string, text: string) -> bool;
}
