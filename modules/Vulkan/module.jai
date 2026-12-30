//
// Vulkan API bindings.
//
// Current version of headers is Vulkan v1.4.372.
//
// We don't link against any Vulkan libraries at load-time. Instead, we give you functions
// to load Vulkan dynamically at runtime.
//
// If you INCLUDE_VMA, it is linked statically (and the platform's libcpp which it requires dynamically).
// 
// TODO(jt): macOS people using these bindings need to distribute libvulkan.1.dylib manually. Can we help them out?
//

#module_parameters(INCLUDE_VMA := true);

// Macros from vulkan headers

VK_NULL_HANDLE :: null;

VK_TRUE:  VkBool32: 1;
VK_FALSE: VkBool32: 0;

VK_WHOLE_SIZE: u64: 0xffff_ffff_ffff_ffff;

VK_QUEUE_FAMILY_IGNORED:   u32: 0xffff_ffff;
VK_REMAINING_ARRAY_LAYERS: u32: 0xffff_ffff;
VK_REMAINING_MIP_LEVELS:   u32: 0xffff_ffff;

VK_ATTACHMENT_UNUSED:      u32: 0xffff_ffff;
VK_SUBPASS_EXTERNAL:       u32: 0xffff_ffff;

VK_MAX_PHYSICAL_DEVICE_NAME_SIZE: u32: 256;
VK_UUID_SIZE:                     u32: 16;
VK_MAX_MEMORY_TYPES:              u32: 32;
VK_MAX_MEMORY_HEAPS:              u32: 16;
VK_MAX_EXTENSION_NAME_SIZE:       u32: 256;
VK_MAX_DESCRIPTION_SIZE:          u32: 256;

VK_API_VERSION_1_0 :: #run VK_MAKE_API_VERSION(0, 1, 0, 0);
VK_API_VERSION_1_1 :: #run VK_MAKE_API_VERSION(0, 1, 1, 0);
VK_API_VERSION_1_2 :: #run VK_MAKE_API_VERSION(0, 1, 2, 0);
VK_API_VERSION_1_3 :: #run VK_MAKE_API_VERSION(0, 1, 3, 0);
VK_API_VERSION_1_4 :: #run VK_MAKE_API_VERSION(0, 1, 4, 0);

VK_MAKE_API_VERSION :: inline (variant:u32, major: u32, minor: u32, patch: u32) -> u32 {
    return (variant << 29) | (major << 22) | (minor << 12) | patch;
}

VK_API_VERSION_VARIANT :: inline (version: u32) -> u32 { return (version >> 29); }
VK_API_VERSION_MAJOR   :: inline (version: u32) -> u32 { return (version >> 22) & 0x3ff; }
VK_API_VERSION_MINOR   :: inline (version: u32) -> u32 { return (version >> 12) & 0x3ff; }
VK_API_VERSION_PATCH   :: inline (version: u32) -> u32 { return version & 0xfff; }

// TODO(jt): @Cleanup VMA bindings are platform independent. We'd rather conditionally include bindings_vma.jai
// instead of the current duplication of bindings/bindings_with_vma. To do that, we'd have to run Bindings_Generator twice:
// once for Vulkan, second time for Vulkan+VMA, omitting all Vulkan stuff. This will make generate.jai more complicated,
// but maybe the result is worth it?

#if OS == .WINDOWS {
    #import "Windows"; // For HANDLE, HINSTANCE, HMONITOR, HWND, SECURITY_ATTRIBUTES... We could define these ourselves.
    
    #if INCLUDE_VMA {
        // We link VMA statically, and it wants to link against the libcpp,
        // so whoever imports this module must link against it.
        lcpp   :: #library,system,link_always "msvcprt";
        libvma :: #library,no_dll "windows/libvma"; // :ManualLibVMA
        
        #load "bindings_windows_with_vma.jai";
    } else {
        #load "bindings_windows.jai";
    }
} else #if OS == .MACOS {
    #if INCLUDE_VMA {
        // We link VMA statically, and it wants to link against the libcpp,
        // so whoever imports this module must link against it.
        lcpp   :: #library,system,link_always "c++";
        libvma :: #library,no_dll "macos/libvma"; // :ManualLibVMA

        #load "bindings_macos_with_vma.jai";
    } else {
        #load "bindings_macos.jai";
    }
} else #if OS == .LINUX || OS == .ANDROID {
    #assert false "Linux not supported yet";
} else #if OS == .ANDROID {
    #assert false "Android not supported yet";
} else {
    #assert false "Unsupported OS";
}

vulkan_load_global_functions :: (vulkan_library: *void, load: (*void, *u8) -> *void #c_call, functions: *Vulkan_Global_Functions = *_vulkan_global_functions) {
    ti := type_info(Vulkan_Global_Functions);
    for ti.members {
        member_address := cast(**void, cast(*u8, functions) + it.offset_in_bytes);
        member_address.* = load(vulkan_library, it.name.data);
    }
}

vulkan_load_instance_functions :: (instance: VkInstance, functions: *Vulkan_Instance_Functions = *_vulkan_instance_functions) {
    ti := type_info(Vulkan_Instance_Functions);
    for ti.members {
        member_address := cast(**void, cast(*u8, functions) + it.offset_in_bytes);
        member_address.* = cast(*void, vkGetInstanceProcAddr(instance, it.name.data));
    }
}

vulkan_load_device_functions :: (device: VkDevice, functions: *Vulkan_Device_Functions = *_vulkan_device_functions) {
    ti := type_info(Vulkan_Device_Functions);
    for ti.members {
        member_address := cast(**void, cast(*u8, functions) + it.offset_in_bytes);
        member_address.* = cast(*void, vkGetDeviceProcAddr(device, it.name.data));
    }
}
