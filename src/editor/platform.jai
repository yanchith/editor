File_Info :: struct {
    name: string;
    absolute_path: string;
    size: s64;

    modification_time: Apollo_Time;

    is_symlink:   bool;
    is_directory: bool;
}

Process_Handle :: #type,isa s64; // Not necessarily the underlying platform handle
PROCESS_HANDLE_INVALID: Process_Handle : -1;

Process_Status :: enum s32 {
    RUNNING;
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
                    
    // Start a process with start_process. You can check in on the outputs with poll_process,
    // which also collects the process once it exits or signals. Stop a process prematurely with kill_process.
    // You should either keep calling poll_process until it naturally exits, or stop it yourself with kill_process.
    //
    // The run_through_os_shell param tells us, whether to route the args through cmd.exe/bash. Sometimes you want that, e.g. to
    // support oneliner shell scripts, but on the other hand calling Ripgrep doesn't need it (and it also introduces problems
    // with missing arg quoting in modules/Process on Unix).
    start_process:                   (args: string, working_directory: string, run_through_os_shell: bool) -> started: bool, Process_Handle;
    poll_process:                    (process_handle: Process_Handle) -> found: bool, Process_Status, exit_code: s64, stdout: /* context.allocator */ string, stderr: /* context.allocator */ string;
    kill_process:                    (process_handle: Process_Handle);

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
