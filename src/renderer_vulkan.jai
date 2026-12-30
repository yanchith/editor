renderer_vulkan_init :: (window: Window_Type, window_width: s32, window_height: s32, arena: *Arena) -> success: bool {
    #if OS == .WINDOWS {
        vulkan_library := LoadLibraryA("vulkan-1.dll");
        if !vulkan_library {
            log_error("Could not load Vulkan dynamic library");
            return false;
        }

        vulkan_load_global_functions(vulkan_library, GetProcAddress);
    } else #if OS == .MACOS {
        // This is for development only! We are not shipping MoltenVK/KosmicKrisp with the editor.
        vulkan_library := dlopen("libvulkan.1.dylib", RTLD_NOW | RTLD_LOCAL);
        if !vulkan_library {
            log("Falling back to VulkanSDK Vulkan dynamic library");
            vulkan_library = dlopen("/usr/local/lib/libvulkan.1.dylib", RTLD_NOW | RTLD_LOCAL);
        }

        if !vulkan_library {
            log_error("Could not load Vulkan dynamic library");
            return false;
        }

        vulkan_load_global_functions(vulkan_library, dlsym);
    } else {
        #assert false "Unsupported OS";
    }

    APPLICATION_NAME :: "editor";

    application_info: VkApplicationInfo;
    application_info.pApplicationName = APPLICATION_NAME;
    application_info.apiVersion       = VK_API_VERSION_1_3;

    instance_layers: [..] *u8;
    instance_layers.allocator = temp;
    #if SANITY {
        // TODO(jt): VK_EXT_debug_utils lets you receive the messages in your own callback.
        array_add(*instance_layers, "VK_LAYER_KHRONOS_validation");
    }

    instance_extensions: [..] *u8;
    instance_extensions.allocator = temp;
    #if OS == .WINDOWS {
        array_add(*instance_extensions, VK_KHR_SURFACE_EXTENSION_NAME);
        array_add(*instance_extensions, VK_KHR_WIN32_SURFACE_EXTENSION_NAME);
    } else #if OS == .MACOS {
        array_add(*instance_extensions, VK_KHR_SURFACE_EXTENSION_NAME);
        array_add(*instance_extensions, VK_EXT_METAL_SURFACE_EXTENSION_NAME);
        // TODO(jt): @Cleanup Remove to see only the KosmicKrisp driver.
        array_add(*instance_extensions, VK_KHR_PORTABILITY_ENUMERATION_EXTENSION_NAME);
    } else {
        #assert false "Unsupported OS";
    }

    instance_create_info: VkInstanceCreateInfo;
    instance_create_info.pApplicationInfo        = *application_info;
    instance_create_info.enabledLayerCount       = cast(u32, instance_layers.count);
    instance_create_info.ppEnabledLayerNames     = instance_layers.data;
    instance_create_info.enabledExtensionCount   = cast(u32, instance_extensions.count);
    instance_create_info.ppEnabledExtensionNames = instance_extensions.data;

    // nocheckin this call takes 150ms on macOS. Is it because of MoltenVK? How expensive is it elsewhere?
    instance: VkInstance;
    check(vkCreateInstance(*instance_create_info, null, *instance));

    vulkan_load_instance_functions(instance);

    physical_device_count: u32;
    check(vkEnumeratePhysicalDevices(instance, *physical_device_count, null));

    physical_devices: [..] VkPhysicalDevice;
    physical_devices.allocator = temp; // We won't be needing these once we pick a suitable device.
    array_resize(*physical_devices, physical_device_count);
    check(vkEnumeratePhysicalDevices(instance, *physical_device_count, physical_devices.data));

    physical_device_index: s64;
    {
        best_physical_device_index := -1;
        best_physical_device_score := -1;
        for physical_devices {
            physical_device_properties: VkPhysicalDeviceProperties2;
            vkGetPhysicalDeviceProperties2(it, *physical_device_properties);

            device_name := to_string(physical_device_properties.properties.deviceName);
            device_type := physical_device_properties.properties.deviceType;

            log("Found physical device [%]: %, %", it_index, device_name, device_type);

            score: s64;
            if device_type == {
                case .VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU;    score = 9000;
                case .VK_PHYSICAL_DEVICE_TYPE_INTEGRATED_GPU;  score = 420;
                case .VK_PHYSICAL_DEVICE_TYPE_VIRTUAL_GPU;     score = 69;
                case .VK_PHYSICAL_DEVICE_TYPE_CPU;             score = 42;
                case .VK_PHYSICAL_DEVICE_TYPE_OTHER;           score = 1;
                case;                                          score = 1;
            }

            if score > best_physical_device_score {
                best_physical_device_index = it_index;
                best_physical_device_score = score;
            }
        }

        physical_device_index = best_physical_device_index;
    }

    if physical_device_index == -1 {
        log_error("Could not find suitable Vulkan physical device");
        return false;
    }

    physical_device := physical_devices[physical_device_index];

    physical_device_properties: VkPhysicalDeviceProperties2;
    vkGetPhysicalDeviceProperties2(physical_device, *physical_device_properties);

    {
        name := to_string(physical_device_properties.properties.deviceName);
        type := physical_device_properties.properties.deviceType;

        log("Selected physical device [%]: %, %", physical_device_index, name, type);
    }

    queue_family_count: u32;
    vkGetPhysicalDeviceQueueFamilyProperties(physical_device, *queue_family_count, null);

    queue_families: [..] VkQueueFamilyProperties;
    queue_families.allocator = temp; // We won't be needing this array once we pick a suitable queue.
    array_resize(*queue_families, queue_family_count);
    vkGetPhysicalDeviceQueueFamilyProperties(physical_device, *queue_family_count, queue_families.data);

    QUEUE_FAMILY_INDEX_INVALID: u32 : U32_MAX;
    queue_family_index: u32 = QUEUE_FAMILY_INDEX_INVALID;
    for queue_families {
        if it.queueFlags & .VK_QUEUE_GRAPHICS_BIT {
            queue_family_index = cast(u32, it_index);
            break;
        }
    }

    if queue_family_index == QUEUE_FAMILY_INDEX_INVALID {
        log_error("Could not find suitable Vulkan queue family");
        return false;
    }

    #if OS == .WINDOWS {
        if !vkGetPhysicalDeviceWin32PresentationSupportKHR(physical_device, queue_family_index) {
            log_error("Graphics queue can't present");
            return false;
        }
    } else #if OS == .MACOS {
        // See vkGetPhysicalDeviceSurfaceSupportKHR.
    } else {
        #assert false "Unsupported OS";
    }

    queue_priorities: f32 = 1.0;

    device_queue_create_info: VkDeviceQueueCreateInfo;
    device_queue_create_info.queueFamilyIndex = queue_family_index;
    device_queue_create_info.queueCount       = 1;
    device_queue_create_info.pQueuePriorities = *queue_priorities;

    device_extensions: [..] *u8;
    device_extensions.allocator = temp;
    array_add(*device_extensions, VK_KHR_SWAPCHAIN_EXTENSION_NAME);

    enabled_vk10_features: VkPhysicalDeviceFeatures;
    enabled_vk10_features.samplerAnisotropy = VK_TRUE; // nocheckin do we actually need this for 2D?

    enabled_vk12_features: VkPhysicalDeviceVulkan12Features;
    enabled_vk12_features.descriptorIndexing                        = VK_TRUE;
    enabled_vk12_features.shaderSampledImageArrayNonUniformIndexing = VK_TRUE;
    enabled_vk12_features.descriptorBindingVariableDescriptorCount  = VK_TRUE;
    enabled_vk12_features.runtimeDescriptorArray                    = VK_TRUE;
    enabled_vk12_features.bufferDeviceAddress                       = VK_TRUE;

    enabled_vk13_features: VkPhysicalDeviceVulkan13Features;
    enabled_vk13_features.pNext            = *enabled_vk12_features;
    enabled_vk13_features.synchronization2 = VK_TRUE;
    enabled_vk13_features.dynamicRendering = VK_TRUE;

    device_create_info: VkDeviceCreateInfo;
    device_create_info.pNext                   = *enabled_vk13_features;
    device_create_info.queueCreateInfoCount    = 1;
    device_create_info.pQueueCreateInfos       = *device_queue_create_info;
    device_create_info.enabledExtensionCount   = cast(u32, device_extensions.count);
    device_create_info.ppEnabledExtensionNames = device_extensions.data;
    device_create_info.pEnabledFeatures        = *enabled_vk10_features;

    device: VkDevice;
    check(vkCreateDevice(physical_device, *device_create_info, null, *device));

    vulkan_load_device_functions(device);

    queue: VkQueue;
    vkGetDeviceQueue(device, queue_family_index, 0, *queue);

    // See VMA_DYNAMIC_VULKAN_FUNCTIONS.
    allocator_vulkan_functions: VmaVulkanFunctions;
    allocator_vulkan_functions.vkGetInstanceProcAddr = vkGetInstanceProcAddr;
    allocator_vulkan_functions.vkGetDeviceProcAddr   = vkGetDeviceProcAddr;

    allocator_create_info: VmaAllocatorCreateInfo;
    allocator_create_info.flags            = .VMA_ALLOCATOR_CREATE_BUFFER_DEVICE_ADDRESS_BIT;
    allocator_create_info.physicalDevice   = physical_device;
    allocator_create_info.device           = device;
    allocator_create_info.pVulkanFunctions = *allocator_vulkan_functions;
    allocator_create_info.instance         = instance;

    allocator: VmaAllocator;
    check(vmaCreateAllocator(*allocator_create_info, *allocator));

    surface: VkSurfaceKHR;
    #if OS == .WINDOWS {
        log("Creating surface from HWND");

        surface_create_info: VkWin32SurfaceCreateInfoKHR;
        surface_create_info.hinstance = GetModuleHandleA(null);
        surface_create_info.hwnd      = window;

        check(vkCreateWin32SurfaceKHR(instance, *surface_create_info, null, *surface));

        log("Created surface from HWND");
    } else #if OS == .MACOS {
        log("Creating surface from Metal");

        init_metal();
        init_additional_metal_selectors();

        metal_device := MTLCreateSystemDefaultDevice();
        metal_layer  := objc_init(objc_alloc(CAMetalLayer));
        CAMetalLayer.setDevice(metal_layer, cast(*MTLDevice, metal_device));
        CAMetalLayer.setPixelFormat(metal_layer, MTLPixelFormatRGBA8Unorm); // nocheckin srgb?
        CAMetalLayer.setFramebufferOnly(metal_layer, YES);
        CALayer_setContentsScale(metal_layer, NSWindow.backingScaleFactor(window));

        view := window.contentView(window);
        NSView.setLayer(view, cast(*NSObject, metal_layer));

        surface_create_info: VkMetalSurfaceCreateInfoEXT;
        surface_create_info.pLayer = metal_layer;

        check(vkCreateMetalSurfaceEXT(instance, *surface_create_info, null, *surface));

        log("Created surface from Metal");
    } else {
        #assert false, "Unsupported OS";
    }

    surface_capabilities: VkSurfaceCapabilitiesKHR;
    vkGetPhysicalDeviceSurfaceCapabilitiesKHR(physical_device, surface, *surface_capabilities);

    swapchain_extent := surface_capabilities.currentExtent;
    if (swapchain_extent.width == U32_MAX) {
        swapchain_extent = { width = cast(u32, window_width), height = cast(u32, window_height) };
    }

    swapchain_image_format := VkFormat.VK_FORMAT_B8G8R8A8_SRGB;

    swapchain_create_info: VkSwapchainCreateInfoKHR;
    swapchain_create_info.surface          = surface;
    swapchain_create_info.minImageCount    = surface_capabilities.minImageCount;
    swapchain_create_info.imageFormat      = swapchain_image_format;
    swapchain_create_info.imageColorSpace  = .VK_COLORSPACE_SRGB_NONLINEAR_KHR;
    swapchain_create_info.imageExtent      = swapchain_extent;
    swapchain_create_info.imageArrayLayers = 1;
    swapchain_create_info.imageUsage       = .VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT;
    swapchain_create_info.preTransform     = .VK_SURFACE_TRANSFORM_IDENTITY_BIT_KHR;
    swapchain_create_info.compositeAlpha   = .VK_COMPOSITE_ALPHA_OPAQUE_BIT_KHR;
    swapchain_create_info.presentMode      = .VK_PRESENT_MODE_FIFO_KHR; // TODO(jt): Try for Mailbox.

    swapchain: VkSwapchainKHR;
    check(vkCreateSwapchainKHR(device, *swapchain_create_info, null, *swapchain));

    swapchain_image_count: u32;
    check(vkGetSwapchainImagesKHR(device, swapchain, *swapchain_image_count, null));

    swapchain_images: [..] VkImage;
    swapchain_images.allocator = arena_allocator(arena);
    swapchain_image_views: [..] VkImageView;
    swapchain_image_views.allocator = arena_allocator(arena);
    array_resize(*swapchain_images, swapchain_image_count);
    array_resize(*swapchain_image_views, swapchain_image_count);
    check(vkGetSwapchainImagesKHR(device, swapchain, *swapchain_image_count, swapchain_images.data));

    for 0..swapchain_image_count - 1 {
        image_view_create_info: VkImageViewCreateInfo;
        image_view_create_info.image            = swapchain_images[it];
        image_view_create_info.viewType         = .VK_IMAGE_VIEW_TYPE_2D;
        image_view_create_info.format           = swapchain_image_format;
        image_view_create_info.subresourceRange = { aspectMask = .VK_IMAGE_ASPECT_COLOR_BIT, levelCount = 1, layerCount = 1 };

        check(vkCreateImageView(device, *image_view_create_info, null, *swapchain_image_views[it]));
    }

    shader_data_buffers: [MAX_FRAMES_IN_FLIGHT] Shader_Data_Buffer;
    vertex_buffers:      [MAX_FRAMES_IN_FLIGHT] Vertex_Buffer;

    for 0..MAX_FRAMES_IN_FLIGHT - 1 {
        vertex_buffer_size := size_of(Vertex) * MAX_VERTICES;

        vertex_buffer_create_info: VkBufferCreateInfo;
        vertex_buffer_create_info.size  = cast(u64, vertex_buffer_size);
        vertex_buffer_create_info.usage = .VK_BUFFER_USAGE_VERTEX_BUFFER_BIT;

        // Note the absence of VMA_ALLOCATION_CREATE_HOST_ACCESS_ALLOW_TRANSFER_INSTEAD_BIT.
        // We require the allocation to succeed for simplicity, implying it is small enough for BAR or having ReBAR enabled.
        vertex_buffer_allocation_create_info: VmaAllocationCreateInfo;
        vertex_buffer_allocation_create_info.flags = .VMA_ALLOCATION_CREATE_HOST_ACCESS_SEQUENTIAL_WRITE_BIT | .VMA_ALLOCATION_CREATE_MAPPED_BIT;
        vertex_buffer_allocation_create_info.usage = .VMA_MEMORY_USAGE_AUTO;

        vertex_buffer: VkBuffer;
        vertex_buffer_allocation: VmaAllocation;
        vertex_buffer_allocation_info: VmaAllocationInfo;
        check(vmaCreateBuffer(allocator, *vertex_buffer_create_info, *vertex_buffer_allocation_create_info,
                              *vertex_buffer, *vertex_buffer_allocation, *vertex_buffer_allocation_info));

        vertex_buffers[it] = { vertex_buffer, vertex_buffer_allocation, vertex_buffer_allocation_info };

        // nocheckin Apparently it is okay to write to a persistently mapped vertex buffer, because
        // queuesubmit acts as a barrier. But... can this be slow? Should we fall back to a staging buffer
        // in some situations, e.g. if there is no BAR/ReBAR or UMA? Can we detect this situation?
        
        // nocheckin maybe Shader_Data should be a push_constant? It's just a matrix + texture index,
        // and we could shrink the matrix.
        
        shader_data_buffer_size := size_of(Shader_Data);
        
        shader_data_buffer_create_info: VkBufferCreateInfo;
        shader_data_buffer_create_info.size  = cast(u64, shader_data_buffer_size);
        shader_data_buffer_create_info.usage = .VK_BUFFER_USAGE_SHADER_DEVICE_ADDRESS_BIT;

        // nocheckin continue here
    }

    renderer_state.arena  = arena;
    renderer_state.window = window;

    renderer_state.instance        = instance;
    renderer_state.physical_device = physical_device;

    renderer_state.device    = device;
    renderer_state.queue     = queue;
    renderer_state.allocator = allocator;
    renderer_state.surface   = surface;

    renderer_state.swapchain_image_format = swapchain_image_format;
    renderer_state.swapchain              = swapchain;
    renderer_state.swapchain_images       = swapchain_images;
    renderer_state.swapchain_image_views  = swapchain_image_views;
    renderer_state.swapchain_extent       = swapchain_extent;
    renderer_state.swapchain_out_of_date  = false;

    renderer_state.shader_data_buffers = shader_data_buffers;
    renderer_state.vertex_buffers      = vertex_buffers;

    // nocheckin cleanup everything we created if we fail.

    return false; // nocheckin
}

renderer_vulkan_update :: (window_width: s32, window_height: s32) {

}

renderer_vulkan_create_texture_r8unorm :: (texture_id: Editor.Texture_ID, data: [] u8, width: s32, height: s32, filter: Editor.Texture_Filter) {

}

renderer_vulkan_create_texture_rgba8unorm :: (texture_id: Editor.Texture_ID, data: [] u8, width: s32, height: s32, filter: Editor.Texture_Filter) {

}

renderer_vulkan_update_texture_r8unorm :: (texture_id: Editor.Texture_ID, data: [] u8, update_rect: IRect) {

}

renderer_vulkan_update_texture_rgba8unorm :: (texture_id: Editor.Texture_ID, data: [] u8, update_rect: IRect) {

}

renderer_vulkan_begin_frame :: (clear_color: Vector4) {

}

renderer_vulkan_submit_frame :: () {

}

renderer_vulkan_draw :: (render_commands: [] Editor.Render_Command) {

}

#scope_file

#import "Window_Type";

#if OS == .WINDOWS {
    #import "Vulkan";
} else #if OS == .MACOS {
    using,except(CAMetalLayer) Vulkan :: #import "Vulkan";
    #import "Metal";

    // TODO(jt): @Cleanup modules are missing CALayer.setContentsScale, so we define it ourselves.
    CALayer_setContentsScale :: (self: *CAMetalLayer, contentsScale: CGFloat) {
        _func: (obj: *void, selector: *void, contentsScale: CGFloat) #c_call;
        _func = xx objc_msgSend;
        _func(self, __additional_metal_selectors.setContentsScale_, contentsScale);
    }

    Additional_Metal_Selectors :: struct {
        setContentsScale_: *void;
    }

    __additional_metal_selectors: Additional_Metal_Selectors;

    init_additional_metal_selectors :: () {
        init_objective_c_selector_struct(*__additional_metal_selectors);
    }
}

MAX_FRAMES_IN_FLIGHT :: 2;

MAX_VERTICES :: 1 << 20;

renderer_state: Renderer_State;
Renderer_State :: struct {
    arena:  *Arena;
    window: *void;

    instance:        VkInstance;
    physical_device: VkPhysicalDevice;

    device:    VkDevice;
    queue:     VkQueue;
    allocator: VmaAllocator;
    surface:   VkSurfaceKHR;

    swapchain_image_format: VkFormat;
    swapchain:              VkSwapchainKHR;
    swapchain_images:       [..] VkImage;
    swapchain_image_views:  [..] VkImageView;
    swapchain_extent:       VkExtent2D;
    swapchain_out_of_date:  bool;

    shader_data_buffers: [MAX_FRAMES_IN_FLIGHT] Shader_Data_Buffer;
    vertex_buffers:      [MAX_FRAMES_IN_FLIGHT] Vertex_Buffer;

    color_pipeline:         VkPipeline;
    text_pipeline:          VkPipeline;
    text_subpixel_pipeline: VkPipeline;

    textures: Table(Editor.Texture_ID, Texture_Data); // We currently aren't careful about allocating textures, but there aren't many. :Malloc
}

Shader_Data :: struct {
    projection_matrix: Matrix4;
}

Shader_Data_Buffer :: struct {
    buffer: VkBuffer;
    allocation: VmaAllocation;
    allocation_info: VmaAllocationInfo;
}

Vertex :: struct {
    position:   Vector2;
    tex_coords: Vector2;
}

Vertex_Buffer :: struct {
    buffer: VkBuffer;
    allocation: VmaAllocation;
    allocation_info: VmaAllocationInfo;
}

Texture_Data :: struct {
    dummy: u32;
}

check :: (result: VkResult, scope := #scope_caller) #expand {
    if result != .VK_SUCCESS {
        log_error("Vulkan returned error: %", result);
        return,invoker false;
    }
}
