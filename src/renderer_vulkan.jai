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

    // TODO(jt): vkCreateInstance takes ~100 milliseconds on Windows/NVIDIA and ~150 milliseconds on macOS.
    // Can we do something about that?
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
    enabled_vk10_features.dualSrcBlend      = VK_TRUE; // For subpixel text rendering.

    enabled_vk12_features: VkPhysicalDeviceVulkan12Features;
    enabled_vk12_features.descriptorIndexing                        = VK_TRUE;
    enabled_vk12_features.shaderSampledImageArrayNonUniformIndexing = VK_TRUE;
    enabled_vk12_features.descriptorBindingVariableDescriptorCount  = VK_TRUE;
    enabled_vk12_features.runtimeDescriptorArray                    = VK_TRUE;
    // enabled_vk12_features.bufferDeviceAddress                       = VK_TRUE; // Enable if we switch from push constants to BDA.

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

    // TODO(jt): vkCreateDevice takes ~50 milliseconds on Windows/NVIDIA. Can we do something about that?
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
    swapchain_create_info.presentMode      = .VK_PRESENT_MODE_FIFO_KHR; // We rely on being blocked by presentation to throttle.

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

    // TODO(jt): This should now all be possible with Timeline Semaphores?
    // Try them after we make a working version to see if they simplify anything.
    fences:                    [MAX_FRAMES_IN_FLIGHT] VkFence;
    image_acquired_semaphores: [MAX_FRAMES_IN_FLIGHT] VkSemaphore;
    
    fence_create_info: VkFenceCreateInfo;
    fence_create_info.flags = .VK_FENCE_CREATE_SIGNALED_BIT;
    semaphore_create_info: VkSemaphoreCreateInfo;

    for 0..MAX_FRAMES_IN_FLIGHT - 1 {
        check(vkCreateFence(device, *fence_create_info, null, *fences[it]));
        check(vkCreateSemaphore(device, *semaphore_create_info, null, *image_acquired_semaphores[it]));
    }
    
    render_complete_semaphores: [..] VkSemaphore;
    render_complete_semaphores.allocator = arena_allocator(arena);
    array_resize(*render_complete_semaphores, swapchain_image_count);
    
    for * render_complete_semaphores {
        check(vkCreateSemaphore(device, *semaphore_create_info, null, it));
    }
    
    rect_instance_buffers: [MAX_FRAMES_IN_FLIGHT] Instance_Buffer;

    for 0..MAX_FRAMES_IN_FLIGHT - 1 {
        rect_instance_buffer_size := size_of(Rect_Instance) * MAX_RECT_INSTANCES;

        rect_instance_buffer_create_info: VkBufferCreateInfo;
        rect_instance_buffer_create_info.size  = cast(u64, rect_instance_buffer_size);
        rect_instance_buffer_create_info.usage = .VK_BUFFER_USAGE_VERTEX_BUFFER_BIT;

        // Note the absence of VMA_ALLOCATION_CREATE_HOST_ACCESS_ALLOW_TRANSFER_INSTEAD_BIT.
        // For now, we require the allocation to succeed for simplicity even if it is not device local.
        // We could add a staging buffer fallback path here.
        rect_instance_buffer_allocation_create_info: VmaAllocationCreateInfo;
        rect_instance_buffer_allocation_create_info.flags = .VMA_ALLOCATION_CREATE_HOST_ACCESS_SEQUENTIAL_WRITE_BIT | .VMA_ALLOCATION_CREATE_MAPPED_BIT;
        rect_instance_buffer_allocation_create_info.usage = .VMA_MEMORY_USAGE_AUTO;

        rect_instance_buffer: VkBuffer;
        rect_instance_buffer_allocation: VmaAllocation;
        rect_instance_buffer_allocation_info: VmaAllocationInfo;
        check(vmaCreateBuffer(allocator, *rect_instance_buffer_create_info, *rect_instance_buffer_allocation_create_info,
                              *rect_instance_buffer, *rect_instance_buffer_allocation, *rect_instance_buffer_allocation_info));

        rect_instance_buffers[it] = { rect_instance_buffer, rect_instance_buffer_allocation, rect_instance_buffer_allocation_info };
    }

    command_pool_create_info: VkCommandPoolCreateInfo;
    command_pool_create_info.flags            = .VK_COMMAND_POOL_CREATE_RESET_COMMAND_BUFFER_BIT;
    command_pool_create_info.queueFamilyIndex = queue_family_index;

    command_pool: VkCommandPool;
    check(vkCreateCommandPool(device, *command_pool_create_info, null, *command_pool));
    
    command_buffers: [MAX_FRAMES_IN_FLIGHT] VkCommandBuffer;
    
    command_buffer_allocate_info: VkCommandBufferAllocateInfo;
    command_buffer_allocate_info.commandPool        = command_pool;
    command_buffer_allocate_info.commandBufferCount = MAX_FRAMES_IN_FLIGHT;

    check(vkAllocateCommandBuffers(device, *command_buffer_allocate_info, command_buffers.data));
    
    texture_descriptor_flags := VkDescriptorBindingFlags.VK_DESCRIPTOR_BINDING_VARIABLE_DESCRIPTOR_COUNT_BIT;
    texture_descriptor_set_layout_binding_flags_create_info: VkDescriptorSetLayoutBindingFlagsCreateInfo;
    texture_descriptor_set_layout_binding_flags_create_info.bindingCount = 1;
    texture_descriptor_set_layout_binding_flags_create_info.pBindingFlags = *texture_descriptor_flags;
    
    texture_descriptor_set_layout_binding: VkDescriptorSetLayoutBinding;
    texture_descriptor_set_layout_binding.descriptorType  = .VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER;
    texture_descriptor_set_layout_binding.descriptorCount = MAX_TEXTURES;
    texture_descriptor_set_layout_binding.stageFlags      = .VK_SHADER_STAGE_FRAGMENT_BIT;
    
    texture_descriptor_set_layout_create_info: VkDescriptorSetLayoutCreateInfo;
    texture_descriptor_set_layout_create_info.pNext        = *texture_descriptor_set_layout_binding_flags_create_info;
    texture_descriptor_set_layout_create_info.bindingCount = 1;
    texture_descriptor_set_layout_create_info.pBindings    = *texture_descriptor_set_layout_binding;
    
    texture_descriptor_set_layout: VkDescriptorSetLayout;
    check(vkCreateDescriptorSetLayout(device, *texture_descriptor_set_layout_create_info, null, *texture_descriptor_set_layout));
    
    texture_descriptor_pool_size: VkDescriptorPoolSize;
    texture_descriptor_pool_size.type            = .VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER;
    texture_descriptor_pool_size.descriptorCount = MAX_TEXTURES;
    
    texture_descriptor_pool_create_info: VkDescriptorPoolCreateInfo;
    texture_descriptor_pool_create_info.maxSets       = 1;
    texture_descriptor_pool_create_info.poolSizeCount = 1;
    texture_descriptor_pool_create_info.pPoolSizes    = *texture_descriptor_pool_size;
    
    texture_descriptor_pool: VkDescriptorPool;
    check(vkCreateDescriptorPool(device, *texture_descriptor_pool_create_info, null, *texture_descriptor_pool));
    
    texture_descriptor_set_variable_descriptor_count := cast(u32, MAX_TEXTURES);
    texture_descriptor_set_variable_descriptor_count_allocate_info: VkDescriptorSetVariableDescriptorCountAllocateInfo;
    texture_descriptor_set_variable_descriptor_count_allocate_info.descriptorSetCount = 1;
    texture_descriptor_set_variable_descriptor_count_allocate_info.pDescriptorCounts  = *texture_descriptor_set_variable_descriptor_count;

    texture_descriptor_set_allocate_info: VkDescriptorSetAllocateInfo;
    texture_descriptor_set_allocate_info.pNext              = *texture_descriptor_set_variable_descriptor_count_allocate_info;
    texture_descriptor_set_allocate_info.descriptorPool     = texture_descriptor_pool;
    texture_descriptor_set_allocate_info.descriptorSetCount = 1;
    texture_descriptor_set_allocate_info.pSetLayouts        = *texture_descriptor_set_layout;

    texture_descriptor_set: VkDescriptorSet;
    check(vkAllocateDescriptorSets(device, *texture_descriptor_set_allocate_info, *texture_descriptor_set));

    /* nocheckin do this write when we create a new texture?
    
    texture_descriptor_set_write: VkWriteDescriptorSet;
    texture_descriptor_set_write.dstSet          = texture_descriptor_set;
    texture_descriptor_set_write.dstBinding      = 0;
    texture_descriptor_set_write.descriptorCount = cast(u32, texture_descriptors.count);
    texture_descriptor_set_write.descriptorType  = .VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER;
    texture_descriptor_set_write.pImageInfo      = texture_descriptors.data;
    */
    
    color_pipeline_layout: VkPipelineLayout;
    color_pipeline: VkPipeline;
    {
        success: bool;
        success=, vs_spirv := load_spirv("color.vert",, temp);
        if !success {
            return false;
        }
        
        success=, fs_spirv := load_spirv("color.frag",, temp);
        if !success {
            return false;
        }
        
        vs_module_create_info: VkShaderModuleCreateInfo;
        vs_module_create_info.codeSize = cast(u64, vs_spirv.count * size_of(u32));
        vs_module_create_info.pCode    = vs_spirv.data;

        vs_module: VkShaderModule;
        check(vkCreateShaderModule(device, *vs_module_create_info, null, *vs_module));

        fs_module_create_info: VkShaderModuleCreateInfo;
        fs_module_create_info.codeSize = cast(u64, fs_spirv.count * size_of(u32));
        fs_module_create_info.pCode    = fs_spirv.data;

        fs_module: VkShaderModule;
        check(vkCreateShaderModule(device, *fs_module_create_info, null, *fs_module));
        
        push_constant_range: VkPushConstantRange;
        push_constant_range.stageFlags = .VK_SHADER_STAGE_VERTEX_BIT;
        push_constant_range.size       = size_of(Push_Constants);

        pipeline_layout_create_info: VkPipelineLayoutCreateInfo;
        pipeline_layout_create_info.setLayoutCount         = 1;
        pipeline_layout_create_info.pSetLayouts            = *texture_descriptor_set_layout;
        pipeline_layout_create_info.pushConstantRangeCount = 1;
        pipeline_layout_create_info.pPushConstantRanges    = *push_constant_range;

        check(vkCreatePipelineLayout(device, *pipeline_layout_create_info, null, *color_pipeline_layout));
        
        vertex_binding: VkVertexInputBindingDescription;
        vertex_binding.binding   = 0;
        vertex_binding.stride    = size_of(Rect_Instance);
        vertex_binding.inputRate = .VK_VERTEX_INPUT_RATE_INSTANCE;
        
        vertex_attributes: [3] VkVertexInputAttributeDescription = [
            { location = 0, binding = 0, format = .VK_FORMAT_R32G32B32A32_SFLOAT, offset = offset_of(Rect_Instance, "rect") },
            { location = 1, binding = 0, format = .VK_FORMAT_R32G32B32A32_SFLOAT, offset = offset_of(Rect_Instance, "texture_rect") },
            { location = 2, binding = 0, format = .VK_FORMAT_R32G32B32A32_SFLOAT, offset = offset_of(Rect_Instance, "color") },
        ];
        
        vertex_input_state: VkPipelineVertexInputStateCreateInfo;
        vertex_input_state.vertexBindingDescriptionCount   = 1;
        vertex_input_state.pVertexBindingDescriptions      = *vertex_binding;
        vertex_input_state.vertexAttributeDescriptionCount = cast(u32, vertex_attributes.count);
        vertex_input_state.pVertexAttributeDescriptions    = vertex_attributes.data;

        input_assembly_state: VkPipelineInputAssemblyStateCreateInfo;
        input_assembly_state.topology = .VK_PRIMITIVE_TOPOLOGY_TRIANGLE_LIST;

        shader_stages: [2] VkPipelineShaderStageCreateInfo = [
            { stage = .VK_SHADER_STAGE_VERTEX_BIT,   module = vs_module, pName = "main" },
            { stage = .VK_SHADER_STAGE_FRAGMENT_BIT, module = fs_module, pName = "main" },
        ];

        viewport_state: VkPipelineViewportStateCreateInfo;
        viewport_state.viewportCount = 1;
        viewport_state.scissorCount  = 1;

        dynamic_states: [2] VkDynamicState = [
            .VK_DYNAMIC_STATE_VIEWPORT,
            .VK_DYNAMIC_STATE_SCISSOR,
        ];
        
        dynamic_state: VkPipelineDynamicStateCreateInfo;
        dynamic_state.dynamicStateCount = cast(u32, dynamic_states.count);
        dynamic_state.pDynamicStates = dynamic_states.data;
        
        rendering_create_info: VkPipelineRenderingCreateInfo;
        rendering_create_info.colorAttachmentCount    = 1;
        rendering_create_info.pColorAttachmentFormats = *swapchain_image_format;

        // nocheckin alpha blending
        color_blend_attachment_state: VkPipelineColorBlendAttachmentState;
        color_blend_attachment_state.colorWriteMask = 0xF;
        
        color_blend_state: VkPipelineColorBlendStateCreateInfo;
        color_blend_state.attachmentCount = 1;
        color_blend_state.pAttachments = *color_blend_attachment_state;

        rasterization_state: VkPipelineRasterizationStateCreateInfo;
        rasterization_state.lineWidth = 1.0;

        multisample_state: VkPipelineMultisampleStateCreateInfo;
        multisample_state.rasterizationSamples = .VK_SAMPLE_COUNT_1_BIT;

        graphics_pipeline_create_info: VkGraphicsPipelineCreateInfo;
        graphics_pipeline_create_info.pNext               = *rendering_create_info;
        graphics_pipeline_create_info.stageCount          = 2;
        graphics_pipeline_create_info.pStages             = shader_stages.data;
        graphics_pipeline_create_info.pVertexInputState   = *vertex_input_state;
        graphics_pipeline_create_info.pInputAssemblyState = *input_assembly_state;
        graphics_pipeline_create_info.pViewportState      = *viewport_state;
        graphics_pipeline_create_info.pRasterizationState = *rasterization_state;
        graphics_pipeline_create_info.pMultisampleState   = *multisample_state;
        graphics_pipeline_create_info.pColorBlendState    = *color_blend_state;
        graphics_pipeline_create_info.pDynamicState       = *dynamic_state;
        graphics_pipeline_create_info.layout              = color_pipeline_layout;
        
        check(vkCreateGraphicsPipelines(device, VK_NULL_HANDLE, 1, *graphics_pipeline_create_info, null, *color_pipeline));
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

    renderer_state.fences                     = fences;
    renderer_state.image_acquired_semaphores  = image_acquired_semaphores;
    renderer_state.render_complete_semaphores = render_complete_semaphores;
    renderer_state.command_buffers            = command_buffers;
    
    renderer_state.rect_instance_buffers = rect_instance_buffers;
    
    renderer_state.texture_descriptor_set = texture_descriptor_set;
    renderer_state.textures.allocator     = arena_allocator(arena);

    // nocheckin cleanup everything we created if we fail, unless there is a fallback renderer?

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

MAX_RECT_INSTANCES :: 1 << 20;
MAX_TEXTURES       :: 64;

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

    fences:                     [MAX_FRAMES_IN_FLIGHT] VkFence;
    image_acquired_semaphores:  [MAX_FRAMES_IN_FLIGHT] VkSemaphore;
    render_complete_semaphores: [..] VkSemaphore;
    command_buffers:            [MAX_FRAMES_IN_FLIGHT] VkCommandBuffer;
    
    rect_instance_buffers: [MAX_FRAMES_IN_FLIGHT] Instance_Buffer;
    
    texture_descriptor_set: VkDescriptorSet;
    textures: [..] Texture;

    color_pipeline:         VkPipeline;
    text_pipeline:          VkPipeline;
    text_subpixel_pipeline: VkPipeline;
}


Push_Constants :: struct {
    projection_matrix: Matrix4;
    texture_index:     u32;
}

Rect_Instance :: struct {
    rect:         Vector4;
    texture_rect: Vector4; // Possibly unused, but there are but a few textureless rects and this way they are all the same size.
    color:        Vector4;
}

Instance_Buffer :: struct {
    buffer: VkBuffer;
    allocation: VmaAllocation;
    allocation_info: VmaAllocationInfo;
}

Texture :: struct {
    dummy: u32;
}

check :: (result: VkResult, scope := #scope_caller) #expand {
    if result != .VK_SUCCESS {
        log_error("Vulkan returned error: %", result);
        return,invoker false;
    }
}

offset_of :: ($T: Type, $member: string) -> u32 {
    for type_info(T).members {
        if it.name == member {
            return cast(u32, it.offset_in_bytes);
        }
    }

    assert(false, "Type '%' does not have member '%'", T, member);
    return U32_MAX;
}

load_spirv :: (name: string) -> success: bool, /* context.allocator */ [] u32 {
    // nocheckin data path... or consider putting the shaders in the executable
    path := tprint("src/renderer_vulkan_shaders/%.spv", name);
    shader_bytes, success := File.read_entire_file(path);
    if !success {
        return false, [];
    }

    log("Loaded % bytes from %", shader_bytes.count, path);

    // TODO(jt): Turn these asserts into soft failure, or just reallocate to fix the alignment?
    assert(shader_bytes.count % size_of(u32) == 0);
    assert(cast(u64, shader_bytes.data) & (size_of(u32) - 1) == 0);

    return true, { shader_bytes.count / size_of(u32), cast(*u32, shader_bytes.data) };
}
