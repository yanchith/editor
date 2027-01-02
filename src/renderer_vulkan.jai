renderer_vulkan_init :: (window: Window_Type, window_width: s32, window_height: s32, arena: *Arena) -> success: bool {
    #if OS == .WINDOWS {
        vulkan_library := LoadLibraryA("vulkan-1.dll");
        if !vulkan_library {
            log_error("Could not load Vulkan library");
            return false;
        }

        vulkan_load_global_functions(vulkan_library, GetProcAddress);
    } else #if OS == .MACOS {
        // This is for development only! We are not shipping MoltenVK/KosmicKrisp with the editor.
        vulkan_library := dlopen("libvulkan.1.dylib", RTLD_NOW | RTLD_LOCAL);
        if !vulkan_library {
            log("Falling back to VulkanSDK Vulkan library");
            vulkan_library = dlopen("/usr/local/lib/libvulkan.1.dylib", RTLD_NOW | RTLD_LOCAL);
        }

        if !vulkan_library {
            log_error("Could not load Vulkan library");
            return false;
        }

        vulkan_load_global_functions(vulkan_library, dlsym);
    } else {
        #assert false "Unsupported OS";
    }
    
    instance_api_version := VK_API_VERSION_1_0;;
    if vkEnumerateInstanceVersion {
        result := vkEnumerateInstanceVersion(*instance_api_version);
        if result == .VK_SUCCESS {
            if instance_api_version < VK_API_VERSION_1_3 {
                log_error("This machine does not support Vulkan 1.3. Try installing newer drivers.");
                return false;
            }
        }
    }
    
    application_info: VkApplicationInfo;
    application_info.pApplicationName = "editor";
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
        // Ideally we want to see both and pick KosmicKrisp, if available.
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
    CheckInit(vkCreateInstance(*instance_create_info, null, *instance));

    vulkan_load_instance_functions(instance);

    physical_device_count: u32;
    CheckInit(vkEnumeratePhysicalDevices(instance, *physical_device_count, null));

    physical_devices: [..] VkPhysicalDevice;
    physical_devices.allocator = temp;
    array_resize(*physical_devices, physical_device_count);
    CheckInit(vkEnumeratePhysicalDevices(instance, *physical_device_count, physical_devices.data));

    physical_device_index: s64;
    {
        best_physical_device_index := -1;
        best_physical_device_score := -1;
        for physical_devices {
            physical_device_properties: VkPhysicalDeviceProperties2;
            vkGetPhysicalDeviceProperties2(it, *physical_device_properties);
            
            properties := physical_device_properties.properties;

            name        := to_string(properties.deviceName);
            type        := properties.deviceType;
            api_version := properties.apiVersion;

            log("Found physical device [%]: %, %, Vulkan API version %.%.%.%",
                it_index, name, type,
                VK_API_VERSION_VARIANT(api_version),
                VK_API_VERSION_MAJOR(api_version),
                VK_API_VERSION_MINOR(api_version),
                VK_API_VERSION_PATCH(api_version));
            
            if api_version < VK_API_VERSION_1_3 {
                continue;
            }

            score: s64;
            if type == {
                case .VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU;    score = 9000;
                case .VK_PHYSICAL_DEVICE_TYPE_INTEGRATED_GPU;  score = 420;
                case .VK_PHYSICAL_DEVICE_TYPE_VIRTUAL_GPU;     score = 69;
                case .VK_PHYSICAL_DEVICE_TYPE_CPU;             score = 42;
                case .VK_PHYSICAL_DEVICE_TYPE_OTHER;           score = 1;
                case;                                          score = 1;
            }

            if score >= best_physical_device_score {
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
        properties := physical_device_properties.properties;
        
        name        := to_string(properties.deviceName);
        type        := properties.deviceType;
        api_version := properties.apiVersion;

        log("Selected physical device [%]: %, %, Vulkan API version %.%.%.%",
            physical_device_index, name, type,
            VK_API_VERSION_VARIANT(api_version),
            VK_API_VERSION_MAJOR(api_version),
            VK_API_VERSION_MINOR(api_version),
            VK_API_VERSION_PATCH(api_version));
    }

    queue_family_count: u32;
    vkGetPhysicalDeviceQueueFamilyProperties(physical_device, *queue_family_count, null);

    queue_families: [..] VkQueueFamilyProperties;
    queue_families.allocator = temp;
    array_resize(*queue_families, queue_family_count);
    vkGetPhysicalDeviceQueueFamilyProperties(physical_device, *queue_family_count, queue_families.data);

    // For simplicity, we do not request a separate, transfer-only queue.
    QUEUE_FAMILY_INDEX_INVALID :: U32_MAX;
    queue_family_index := QUEUE_FAMILY_INDEX_INVALID;
    for queue_families {
        // Maybe we shouldn't be checking for transfer, because some implementations may not advertise it
        // on the graphics queue even if they support it? (It is only required to advertise since 1.4.)
        supports_graphics := it.queueFlags & .VK_QUEUE_GRAPHICS_BIT;
        supports_transfer := it.queueFlags & .VK_QUEUE_TRANSFER_BIT;
        
        if supports_graphics && supports_transfer {
            queue_family_index = cast(u32, it_index);
            break;
        }
    }
    
    if queue_family_index == QUEUE_FAMILY_INDEX_INVALID {
        log_error("Could not find a queue family that supports graphics and transfer");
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
    CheckInit(vkCreateDevice(physical_device, *device_create_info, null, *device));

    vulkan_load_device_functions(device);

    queue: VkQueue;
    vkGetDeviceQueue(device, queue_family_index, 0, *queue);

    // See VMA_DYNAMIC_VULKAN_FUNCTIONS.
    allocator_vulkan_functions: VmaVulkanFunctions;
    allocator_vulkan_functions.vkGetInstanceProcAddr = vkGetInstanceProcAddr;
    allocator_vulkan_functions.vkGetDeviceProcAddr   = vkGetDeviceProcAddr;

    allocator_create_info: VmaAllocatorCreateInfo;
    // Enable if we need BDA.
    // allocator_create_info.flags            = .VMA_ALLOCATOR_CREATE_BUFFER_DEVICE_ADDRESS_BIT;
    allocator_create_info.physicalDevice   = physical_device;
    allocator_create_info.device           = device;
    allocator_create_info.pVulkanFunctions = *allocator_vulkan_functions;
    allocator_create_info.instance         = instance;

    allocator: VmaAllocator;
    CheckInit(vmaCreateAllocator(*allocator_create_info, *allocator));

    surface: VkSurfaceKHR;
    #if OS == .WINDOWS {
        log("Creating surface from HWND");

        surface_create_info: VkWin32SurfaceCreateInfoKHR;
        surface_create_info.hinstance = GetModuleHandleA(null);
        surface_create_info.hwnd      = window;

        CheckInit(vkCreateWin32SurfaceKHR(instance, *surface_create_info, null, *surface));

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

        CheckInit(vkCreateMetalSurfaceEXT(instance, *surface_create_info, null, *surface));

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
    CheckInit(vkCreateSwapchainKHR(device, *swapchain_create_info, null, *swapchain));

    swapchain_image_count: u32;
    CheckInit(vkGetSwapchainImagesKHR(device, swapchain, *swapchain_image_count, null));

    swapchain_images: [..] VkImage;
    swapchain_images.allocator = arena_allocator(arena);
    swapchain_image_views: [..] VkImageView;
    swapchain_image_views.allocator = arena_allocator(arena);
    array_resize(*swapchain_images, swapchain_image_count);
    array_resize(*swapchain_image_views, swapchain_image_count);
    CheckInit(vkGetSwapchainImagesKHR(device, swapchain, *swapchain_image_count, swapchain_images.data));

    for 0..swapchain_image_count - 1 {
        image_view_create_info: VkImageViewCreateInfo;
        image_view_create_info.image            = swapchain_images[it];
        image_view_create_info.viewType         = .VK_IMAGE_VIEW_TYPE_2D;
        image_view_create_info.format           = swapchain_image_format;
        image_view_create_info.subresourceRange = { aspectMask = .VK_IMAGE_ASPECT_COLOR_BIT, levelCount = 1, layerCount = 1 };

        CheckInit(vkCreateImageView(device, *image_view_create_info, null, *swapchain_image_views[it]));
    }

    // TODO(jt): This should now all be possible with Timeline Semaphores?
    // Try them after we make a working version to see if they simplify anything.
    fences:                    [MAX_FRAMES_IN_FLIGHT] VkFence;
    image_acquired_semaphores: [MAX_FRAMES_IN_FLIGHT] VkSemaphore;

    fence_create_info: VkFenceCreateInfo;
    fence_create_info.flags = .VK_FENCE_CREATE_SIGNALED_BIT;
    semaphore_create_info: VkSemaphoreCreateInfo;

    for 0..MAX_FRAMES_IN_FLIGHT - 1 {
        CheckInit(vkCreateFence(device, *fence_create_info, null, *fences[it]));
        CheckInit(vkCreateSemaphore(device, *semaphore_create_info, null, *image_acquired_semaphores[it]));
    }

    render_complete_semaphores: [..] VkSemaphore;
    render_complete_semaphores.allocator = arena_allocator(arena);
    array_resize(*render_complete_semaphores, swapchain_image_count);

    for * render_complete_semaphores {
        CheckInit(vkCreateSemaphore(device, *semaphore_create_info, null, it));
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
        CheckInit(vmaCreateBuffer(allocator, *rect_instance_buffer_create_info, *rect_instance_buffer_allocation_create_info,
                                   *rect_instance_buffer, *rect_instance_buffer_allocation, *rect_instance_buffer_allocation_info));

        rect_instance_buffers[it] = { rect_instance_buffer, rect_instance_buffer_allocation, rect_instance_buffer_allocation_info, 0 };
    }

    command_pool_create_info: VkCommandPoolCreateInfo;
    command_pool_create_info.flags            = .VK_COMMAND_POOL_CREATE_RESET_COMMAND_BUFFER_BIT;
    command_pool_create_info.queueFamilyIndex = queue_family_index;

    command_pool: VkCommandPool;
    CheckInit(vkCreateCommandPool(device, *command_pool_create_info, null, *command_pool));

    command_buffers: [MAX_FRAMES_IN_FLIGHT] VkCommandBuffer;

    command_buffer_allocate_info: VkCommandBufferAllocateInfo;
    command_buffer_allocate_info.commandPool        = command_pool;
    command_buffer_allocate_info.commandBufferCount = MAX_FRAMES_IN_FLIGHT;

    CheckInit(vkAllocateCommandBuffers(device, *command_buffer_allocate_info, command_buffers.data));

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
    CheckInit(vkCreateDescriptorSetLayout(device, *texture_descriptor_set_layout_create_info, null, *texture_descriptor_set_layout));

    texture_descriptor_pool_size: VkDescriptorPoolSize;
    texture_descriptor_pool_size.type            = .VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER;
    texture_descriptor_pool_size.descriptorCount = MAX_TEXTURES;

    texture_descriptor_pool_create_info: VkDescriptorPoolCreateInfo;
    texture_descriptor_pool_create_info.maxSets       = 1;
    texture_descriptor_pool_create_info.poolSizeCount = 1;
    texture_descriptor_pool_create_info.pPoolSizes    = *texture_descriptor_pool_size;

    texture_descriptor_pool: VkDescriptorPool;
    CheckInit(vkCreateDescriptorPool(device, *texture_descriptor_pool_create_info, null, *texture_descriptor_pool));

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
    CheckInit(vkAllocateDescriptorSets(device, *texture_descriptor_set_allocate_info, *texture_descriptor_set));

    /* nocheckin do this write when we create a new texture?

    texture_descriptor_set_write: VkWriteDescriptorSet;
    texture_descriptor_set_write.dstSet          = texture_descriptor_set;
    texture_descriptor_set_write.dstBinding      = 0;
    texture_descriptor_set_write.descriptorCount = cast(u32, texture_descriptors.count);
    texture_descriptor_set_write.descriptorType  = .VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER;
    texture_descriptor_set_write.pImageInfo      = texture_descriptors.data;
    */

    // For pipeline layout compatibility reasons, all pipelines share the same push constants.
    pipeline_push_constant_range: VkPushConstantRange;
    pipeline_push_constant_range.stageFlags = .VK_SHADER_STAGE_VERTEX_BIT;
    pipeline_push_constant_range.size       = size_of(Push_Constants);
    
    // All pipelines share the same vertex input state, but some ignore parts of the data.
    pipeline_vertex_binding: VkVertexInputBindingDescription;
    pipeline_vertex_binding.binding   = 0;
    pipeline_vertex_binding.stride    = size_of(Rect_Instance);
    pipeline_vertex_binding.inputRate = .VK_VERTEX_INPUT_RATE_INSTANCE;

    pipeline_vertex_attributes: [3] VkVertexInputAttributeDescription = [
        { location = 0, binding = 0, format = .VK_FORMAT_R32G32B32A32_SFLOAT, offset = offset_of(Rect_Instance, "rect") },
        { location = 1, binding = 0, format = .VK_FORMAT_R32G32B32A32_SFLOAT, offset = offset_of(Rect_Instance, "texture_rect") },
        { location = 2, binding = 0, format = .VK_FORMAT_R32G32B32A32_SFLOAT, offset = offset_of(Rect_Instance, "color") },
    ];
    
    pipeline_vertex_input_state: VkPipelineVertexInputStateCreateInfo;
    pipeline_vertex_input_state.vertexBindingDescriptionCount   = 1;
    pipeline_vertex_input_state.pVertexBindingDescriptions      = *pipeline_vertex_binding;
    pipeline_vertex_input_state.vertexAttributeDescriptionCount = cast(u32, pipeline_vertex_attributes.count);
    pipeline_vertex_input_state.pVertexAttributeDescriptions    = pipeline_vertex_attributes.data;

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
        CheckInit(vkCreateShaderModule(device, *vs_module_create_info, null, *vs_module));

        fs_module_create_info: VkShaderModuleCreateInfo;
        fs_module_create_info.codeSize = cast(u64, fs_spirv.count * size_of(u32));
        fs_module_create_info.pCode    = fs_spirv.data;

        fs_module: VkShaderModule;
        CheckInit(vkCreateShaderModule(device, *fs_module_create_info, null, *fs_module));

        pipeline_layout_create_info: VkPipelineLayoutCreateInfo;
        pipeline_layout_create_info.pushConstantRangeCount = 1;
        pipeline_layout_create_info.pPushConstantRanges    = *pipeline_push_constant_range;

        CheckInit(vkCreatePipelineLayout(device, *pipeline_layout_create_info, null, *color_pipeline_layout));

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

        color_blend_attachment_state: VkPipelineColorBlendAttachmentState;
        color_blend_attachment_state.blendEnable         = VK_TRUE;
        color_blend_attachment_state.srcColorBlendFactor = .VK_BLEND_FACTOR_SRC_ALPHA;
        color_blend_attachment_state.dstColorBlendFactor = .VK_BLEND_FACTOR_ONE_MINUS_SRC_ALPHA;
        color_blend_attachment_state.colorBlendOp        = .VK_BLEND_OP_ADD;
        color_blend_attachment_state.srcAlphaBlendFactor = .VK_BLEND_FACTOR_SRC_ALPHA;
        color_blend_attachment_state.dstAlphaBlendFactor = .VK_BLEND_FACTOR_ONE_MINUS_SRC_ALPHA;
        color_blend_attachment_state.alphaBlendOp        = .VK_BLEND_OP_ADD;
        color_blend_attachment_state.colorWriteMask      = .VK_COLOR_COMPONENT_R_BIT | .VK_COLOR_COMPONENT_G_BIT | .VK_COLOR_COMPONENT_B_BIT | .VK_COLOR_COMPONENT_A_BIT;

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
        graphics_pipeline_create_info.pVertexInputState   = *pipeline_vertex_input_state;
        graphics_pipeline_create_info.pInputAssemblyState = *input_assembly_state;
        graphics_pipeline_create_info.pViewportState      = *viewport_state;
        graphics_pipeline_create_info.pRasterizationState = *rasterization_state;
        graphics_pipeline_create_info.pMultisampleState   = *multisample_state;
        graphics_pipeline_create_info.pColorBlendState    = *color_blend_state;
        graphics_pipeline_create_info.pDynamicState       = *dynamic_state;
        graphics_pipeline_create_info.layout              = color_pipeline_layout;

        CheckInit(vkCreateGraphicsPipelines(device, VK_NULL_HANDLE, 1, *graphics_pipeline_create_info, null, *color_pipeline));
    }
    
    text_pipeline_layout: VkPipelineLayout;
    text_pipeline: VkPipeline;
    {
        success: bool;
        success=, vs_spirv := load_spirv("text.vert",, temp);
        if !success {
            return false;
        }

        success=, fs_spirv := load_spirv("text.frag",, temp);
        if !success {
            return false;
        }

        vs_module_create_info: VkShaderModuleCreateInfo;
        vs_module_create_info.codeSize = cast(u64, vs_spirv.count * size_of(u32));
        vs_module_create_info.pCode    = vs_spirv.data;

        vs_module: VkShaderModule;
        CheckInit(vkCreateShaderModule(device, *vs_module_create_info, null, *vs_module));

        fs_module_create_info: VkShaderModuleCreateInfo;
        fs_module_create_info.codeSize = cast(u64, fs_spirv.count * size_of(u32));
        fs_module_create_info.pCode    = fs_spirv.data;

        fs_module: VkShaderModule;
        CheckInit(vkCreateShaderModule(device, *fs_module_create_info, null, *fs_module));

        pipeline_layout_create_info: VkPipelineLayoutCreateInfo;
        pipeline_layout_create_info.setLayoutCount         = 1;
        pipeline_layout_create_info.pSetLayouts            = *texture_descriptor_set_layout;
        pipeline_layout_create_info.pushConstantRangeCount = 1;
        pipeline_layout_create_info.pPushConstantRanges    = *pipeline_push_constant_range;

        CheckInit(vkCreatePipelineLayout(device, *pipeline_layout_create_info, null, *text_pipeline_layout));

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

        color_blend_attachment_state: VkPipelineColorBlendAttachmentState;
        color_blend_attachment_state.blendEnable         = VK_TRUE;
        color_blend_attachment_state.srcColorBlendFactor = .VK_BLEND_FACTOR_SRC_ALPHA;
        color_blend_attachment_state.dstColorBlendFactor = .VK_BLEND_FACTOR_ONE_MINUS_SRC_ALPHA;
        color_blend_attachment_state.colorBlendOp        = .VK_BLEND_OP_ADD;
        color_blend_attachment_state.srcAlphaBlendFactor = .VK_BLEND_FACTOR_SRC_ALPHA;
        color_blend_attachment_state.dstAlphaBlendFactor = .VK_BLEND_FACTOR_ONE_MINUS_SRC_ALPHA;
        color_blend_attachment_state.alphaBlendOp        = .VK_BLEND_OP_ADD;
        color_blend_attachment_state.colorWriteMask      = .VK_COLOR_COMPONENT_R_BIT | .VK_COLOR_COMPONENT_G_BIT | .VK_COLOR_COMPONENT_B_BIT | .VK_COLOR_COMPONENT_A_BIT;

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
        graphics_pipeline_create_info.pVertexInputState   = *pipeline_vertex_input_state;
        graphics_pipeline_create_info.pInputAssemblyState = *input_assembly_state;
        graphics_pipeline_create_info.pViewportState      = *viewport_state;
        graphics_pipeline_create_info.pRasterizationState = *rasterization_state;
        graphics_pipeline_create_info.pMultisampleState   = *multisample_state;
        graphics_pipeline_create_info.pColorBlendState    = *color_blend_state;
        graphics_pipeline_create_info.pDynamicState       = *dynamic_state;
        graphics_pipeline_create_info.layout              = color_pipeline_layout;

        CheckInit(vkCreateGraphicsPipelines(device, VK_NULL_HANDLE, 1, *graphics_pipeline_create_info, null, *text_pipeline));
    }
    
    text_subpixel_pipeline_layout: VkPipelineLayout;
    text_subpixel_pipeline: VkPipeline;
    {
        success: bool;
        success=, vs_spirv := load_spirv("text.vert",, temp);
        if !success {
            return false;
        }

        success=, fs_spirv := load_spirv("text.frag",, temp);
        if !success {
            return false;
        }

        vs_module_create_info: VkShaderModuleCreateInfo;
        vs_module_create_info.codeSize = cast(u64, vs_spirv.count * size_of(u32));
        vs_module_create_info.pCode    = vs_spirv.data;

        vs_module: VkShaderModule;
        CheckInit(vkCreateShaderModule(device, *vs_module_create_info, null, *vs_module));

        fs_module_create_info: VkShaderModuleCreateInfo;
        fs_module_create_info.codeSize = cast(u64, fs_spirv.count * size_of(u32));
        fs_module_create_info.pCode    = fs_spirv.data;

        fs_module: VkShaderModule;
        CheckInit(vkCreateShaderModule(device, *fs_module_create_info, null, *fs_module));

        pipeline_layout_create_info: VkPipelineLayoutCreateInfo;
        pipeline_layout_create_info.setLayoutCount         = 1;
        pipeline_layout_create_info.pSetLayouts            = *texture_descriptor_set_layout;
        pipeline_layout_create_info.pushConstantRangeCount = 1;
        pipeline_layout_create_info.pPushConstantRanges    = *pipeline_push_constant_range;

        CheckInit(vkCreatePipelineLayout(device, *pipeline_layout_create_info, null, *text_subpixel_pipeline_layout));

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
        // Dual source blending doesn't need a color attachment. The blend weight only exists temporarily and is not written.

        color_blend_attachment_state: VkPipelineColorBlendAttachmentState;
        color_blend_attachment_state.blendEnable         = VK_TRUE;
        color_blend_attachment_state.srcColorBlendFactor = .VK_BLEND_FACTOR_SRC1_COLOR;
        color_blend_attachment_state.dstColorBlendFactor = .VK_BLEND_FACTOR_ONE_MINUS_SRC1_COLOR;
        color_blend_attachment_state.colorBlendOp        = .VK_BLEND_OP_ADD;
        color_blend_attachment_state.srcAlphaBlendFactor = .VK_BLEND_FACTOR_SRC1_ALPHA;
        color_blend_attachment_state.dstAlphaBlendFactor = .VK_BLEND_FACTOR_ONE_MINUS_SRC1_ALPHA;
        color_blend_attachment_state.alphaBlendOp        = .VK_BLEND_OP_ADD;
        color_blend_attachment_state.colorWriteMask      = .VK_COLOR_COMPONENT_R_BIT | .VK_COLOR_COMPONENT_G_BIT | .VK_COLOR_COMPONENT_B_BIT | .VK_COLOR_COMPONENT_A_BIT;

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
        graphics_pipeline_create_info.pVertexInputState   = *pipeline_vertex_input_state;
        graphics_pipeline_create_info.pInputAssemblyState = *input_assembly_state;
        graphics_pipeline_create_info.pViewportState      = *viewport_state;
        graphics_pipeline_create_info.pRasterizationState = *rasterization_state;
        graphics_pipeline_create_info.pMultisampleState   = *multisample_state;
        graphics_pipeline_create_info.pColorBlendState    = *color_blend_state;
        graphics_pipeline_create_info.pDynamicState       = *dynamic_state;
        graphics_pipeline_create_info.layout              = color_pipeline_layout;

        CheckInit(vkCreateGraphicsPipelines(device, VK_NULL_HANDLE, 1, *graphics_pipeline_create_info, null, *text_subpixel_pipeline));
    }

    state := *renderer_state;

    state.arena  = arena;
    state.window = window;

    state.instance        = instance;
    state.physical_device = physical_device;

    state.device    = device;
    state.queue     = queue;
    state.allocator = allocator;
    state.surface   = surface;

    state.swapchain_image_format = swapchain_image_format;
    state.swapchain              = swapchain;
    state.swapchain_images       = swapchain_images;
    state.swapchain_image_views  = swapchain_image_views;
    state.swapchain_extent       = swapchain_extent;
    state.swapchain_out_of_date  = false;

    state.fences                     = fences;
    state.image_acquired_semaphores  = image_acquired_semaphores;
    state.render_complete_semaphores = render_complete_semaphores;
    state.command_buffers            = command_buffers;

    state.rect_instance_buffers = rect_instance_buffers;

    state.texture_descriptor_set = texture_descriptor_set;
    
    state.color_pipeline_layout         = color_pipeline_layout;
    state.color_pipeline                = color_pipeline;
    state.text_pipeline_layout          = text_pipeline_layout;
    state.text_pipeline                 = text_pipeline;
    state.text_subpixel_pipeline_layout = text_subpixel_pipeline_layout;
    state.text_subpixel_pipeline        = text_subpixel_pipeline;

    // nocheckin cleanup everything we created if we fail, unless there is a fallback renderer?

    return true;
}

renderer_vulkan_update :: (_window_width: s32, _window_height: s32) {
    window_width  := cast(u32, _window_width);
    window_height := cast(u32, _window_height);
    if window_width == 0   return;
    if window_height == 0  return;

    state := *renderer_state;

    if window_width != state.swapchain_extent.width || window_height != state.swapchain_extent.height {
        state.swapchain_extent = { width = window_width, height = window_height };
        state.swapchain_out_of_date = true;
    }

    if state.swapchain_out_of_date {
        old_swapchain := state.swapchain;

        Check(vkDeviceWaitIdle(state.device));

        surface_capabilities: VkSurfaceCapabilitiesKHR;
        Check(vkGetPhysicalDeviceSurfaceCapabilitiesKHR(state.physical_device, state.surface, *surface_capabilities));

        swapchain_create_info: VkSwapchainCreateInfoKHR;
        swapchain_create_info.surface          = state.surface;
        swapchain_create_info.minImageCount    = surface_capabilities.minImageCount;
        swapchain_create_info.imageFormat      = state.swapchain_image_format;
        swapchain_create_info.imageColorSpace  = .VK_COLORSPACE_SRGB_NONLINEAR_KHR;
        swapchain_create_info.imageExtent      = state.swapchain_extent;
        swapchain_create_info.imageArrayLayers = 1;
        swapchain_create_info.imageUsage       = .VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT;
        swapchain_create_info.preTransform     = .VK_SURFACE_TRANSFORM_IDENTITY_BIT_KHR;
        swapchain_create_info.compositeAlpha   = .VK_COMPOSITE_ALPHA_OPAQUE_BIT_KHR;
        swapchain_create_info.presentMode      = .VK_PRESENT_MODE_FIFO_KHR; // We rely on being blocked by presentation to throttle.
        swapchain_create_info.oldSwapchain     = old_swapchain;

        Check(vkCreateSwapchainKHR(state.device, *swapchain_create_info, null, *state.swapchain));

        for state.swapchain_image_views {
            vkDestroyImageView(state.device, it, null);
        }

        swapchain_image_count: u32;
        Check(vkGetSwapchainImagesKHR(state.device, state.swapchain, *swapchain_image_count, null));
        array_resize(*state.swapchain_images, swapchain_image_count);
        array_resize(*state.swapchain_image_views, swapchain_image_count);

        Check(vkGetSwapchainImagesKHR(state.device, state.swapchain, *swapchain_image_count, state.swapchain_images.data));
        for 0..swapchain_image_count - 1 {
            image_view_create_info: VkImageViewCreateInfo;
            image_view_create_info.image            = state.swapchain_images[it];
            image_view_create_info.viewType         = .VK_IMAGE_VIEW_TYPE_2D;
            image_view_create_info.format           = state.swapchain_image_format;
            image_view_create_info.subresourceRange = { aspectMask = .VK_IMAGE_ASPECT_COLOR_BIT, levelCount = 1, layerCount = 1 };

            Check(vkCreateImageView(state.device, *image_view_create_info, null, *state.swapchain_image_views[it]));
        }

        for state.render_complete_semaphores {
            vkDestroySemaphore(state.device, it, null);
        }

        semaphore_create_info: VkSemaphoreCreateInfo;

        array_resize(*state.render_complete_semaphores, swapchain_image_count);
        for * state.render_complete_semaphores {
            Check(vkCreateSemaphore(state.device, *semaphore_create_info, null, it));
        }

        vkDestroySwapchainKHR(state.device, old_swapchain, null);

        state.swapchain_out_of_date = false;
    }
}

renderer_vulkan_create_texture_r8unorm :: (texture_id: Editor.Texture_ID, data: [] u8, _width: s32, _height: s32, filter: Editor.Texture_Filter) {
    PIXEL_SIZE :: 1;
    
    if texture_id >= MAX_TEXTURES {
        log_error("Can't create texture id=%, max supported texture count is %", texture_id, MAX_TEXTURES);
        return;
    }

    state := *renderer_state;
    
    texture    := *state.textures[texture_id];
    descriptor := *state.texture_descriptors[texture_id];
    if texture.occupied {
        log_error("Can't create exture id=%, already exists", texture_id);
        return;
    }
    
    width  := cast(u32, _width);
    height := cast(u32, _height);
    
    texture.format = .VK_FORMAT_R8_UNORM;
    texture.width  = width;
    texture.height = height;
    
    image_create_info: VkImageCreateInfo;
    image_create_info.imageType     = .VK_IMAGE_TYPE_2D;
    image_create_info.format        = .VK_FORMAT_R8G8B8A8_UNORM;
    image_create_info.extent        = { width = width, height = height, depth = 1 };
    image_create_info.mipLevels     = 1; 
    image_create_info.arrayLayers   = 1;
    image_create_info.samples       = .VK_SAMPLE_COUNT_1_BIT;
    image_create_info.tiling        = .VK_IMAGE_TILING_OPTIMAL;
    image_create_info.usage         = .VK_IMAGE_USAGE_TRANSFER_DST_BIT | .VK_IMAGE_USAGE_SAMPLED_BIT;
    image_create_info.initialLayout = .VK_IMAGE_LAYOUT_UNDEFINED;
    
    image_allocation_create_info: VmaAllocationCreateInfo;
    image_allocation_create_info.usage = .VMA_MEMORY_USAGE_AUTO;
    
    Check(vmaCreateImage(state.allocator, *image_create_info, *image_allocation_create_info, *texture.image, *texture.allocation, null));
    
    upload_buffer_create_info: VkBufferCreateInfo;
    upload_buffer_create_info.size  = width * height * PIXEL_SIZE;
    upload_buffer_create_info.usage = .VK_BUFFER_USAGE_TRANSFER_SRC_BIT;
    
    upload_buffer_allocation_create_info: VmaAllocationCreateInfo;
    upload_buffer_allocation_create_info.flags = .VMA_ALLOCATION_CREATE_HOST_ACCESS_SEQUENTIAL_WRITE_BIT | .VMA_ALLOCATION_CREATE_MAPPED_BIT;
    upload_buffer_allocation_create_info.usage = .VMA_MEMORY_USAGE_AUTO;

    upload_buffer: VkBuffer;
    upload_buffer_allocation: VmaAllocation;
    upload_buffer_allocation_info: VmaAllocationInfo;
    Check(vmaCreateBuffer(state.allocator, *upload_buffer_create_info, *upload_buffer_allocation_create_info,
                          *upload_buffer, *upload_buffer_allocation, *upload_buffer_allocation_info));
}

renderer_vulkan_create_texture_rgba8unorm :: (texture_id: Editor.Texture_ID, data: [] u8, width: s32, height: s32, filter: Editor.Texture_Filter) {

}

renderer_vulkan_update_texture_r8unorm :: (texture_id: Editor.Texture_ID, data: [] u8, update_rect: IRect) {

}

renderer_vulkan_update_texture_rgba8unorm :: (texture_id: Editor.Texture_ID, data: [] u8, update_rect: IRect) {

}

renderer_vulkan_begin_frame :: (clear_color: Vector4) {
    state := *renderer_state;
    if state.frame_command_buffer {
        log_error("A frame has already been started. Finish it with renderer_submit_frame().");
        return;
    }

    Check(vkWaitForFences(state.device, 1, *state.fences[state.frame_index], VK_TRUE, U64_MAX));
    Check(vkResetFences(state.device, 1, *state.fences[state.frame_index]));

    CheckSwapchain(
        vkAcquireNextImageKHR(state.device, state.swapchain, U64_MAX, state.image_acquired_semaphores[state.frame_index], VK_NULL_HANDLE, *state.image_index),
        *state.swapchain_out_of_date,
    );

    command_buffer := state.command_buffers[state.frame_index];
    state.frame_command_buffer = command_buffer;

    vkResetCommandBuffer(command_buffer, 0);

    command_buffer_begin_info: VkCommandBufferBeginInfo;
    command_buffer_begin_info.flags = .VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT;

    Check(vkBeginCommandBuffer(command_buffer, *command_buffer_begin_info));

    render_barrier: VkImageMemoryBarrier2;
    render_barrier.srcStageMask     = VK_PIPELINE_STAGE_2_COLOR_ATTACHMENT_OUTPUT_BIT;
    render_barrier.srcAccessMask    = 0;
    render_barrier.dstStageMask     = VK_PIPELINE_STAGE_2_COLOR_ATTACHMENT_OUTPUT_BIT;
    render_barrier.dstAccessMask    = VK_ACCESS_2_COLOR_ATTACHMENT_READ_BIT | VK_ACCESS_2_COLOR_ATTACHMENT_WRITE_BIT;
    render_barrier.oldLayout        = .VK_IMAGE_LAYOUT_UNDEFINED;
    render_barrier.newLayout        = .VK_IMAGE_LAYOUT_ATTACHMENT_OPTIMAL;
    render_barrier.image            = state.swapchain_images[state.image_index];
    render_barrier.subresourceRange = { aspectMask = .VK_IMAGE_ASPECT_COLOR_BIT, levelCount = 1, layerCount = 1 };

    render_dependency_info: VkDependencyInfo;
    render_dependency_info.imageMemoryBarrierCount = 1;
    render_dependency_info.pImageMemoryBarriers    = *render_barrier;

    vkCmdPipelineBarrier2(command_buffer, *render_dependency_info);
}

renderer_vulkan_submit_frame :: () {
    state := *renderer_state;
    if !state.frame_command_buffer {
        log_error("A frame has not been started. Start it with renderer_begin_frame().");
        return;
    }

    command_buffer := state.frame_command_buffer;

    present_barrier: VkImageMemoryBarrier2;
    present_barrier.srcStageMask = VK_PIPELINE_STAGE_2_COLOR_ATTACHMENT_OUTPUT_BIT;
    present_barrier.srcAccessMask = VK_ACCESS_2_COLOR_ATTACHMENT_WRITE_BIT;
    present_barrier.dstStageMask = VK_PIPELINE_STAGE_2_COLOR_ATTACHMENT_OUTPUT_BIT;
    present_barrier.dstAccessMask = 0;
    present_barrier.oldLayout = .VK_IMAGE_LAYOUT_ATTACHMENT_OPTIMAL;
    present_barrier.newLayout = .VK_IMAGE_LAYOUT_PRESENT_SRC_KHR;
    present_barrier.image = state.swapchain_images[state.image_index];
    present_barrier.subresourceRange = { aspectMask = .VK_IMAGE_ASPECT_COLOR_BIT, levelCount = 1, layerCount = 1 };

    present_dependency_info: VkDependencyInfo;
    present_dependency_info.imageMemoryBarrierCount = 1;
    present_dependency_info.pImageMemoryBarriers = *present_barrier;

    vkCmdPipelineBarrier2(command_buffer, *present_dependency_info);

    vkEndCommandBuffer(command_buffer);

    wait_semaphore_info: VkSemaphoreSubmitInfo;
    wait_semaphore_info.semaphore = state.image_acquired_semaphores[state.frame_index];
    wait_semaphore_info.stageMask = VK_PIPELINE_STAGE_2_COLOR_ATTACHMENT_OUTPUT_BIT;

    command_buffer_submit_info: VkCommandBufferSubmitInfo;
    command_buffer_submit_info.commandBuffer = command_buffer;

    signal_semaphore_info: VkSemaphoreSubmitInfo;
    signal_semaphore_info.semaphore = state.render_complete_semaphores[state.image_index];
    signal_semaphore_info.stageMask = VK_PIPELINE_STAGE_2_COLOR_ATTACHMENT_OUTPUT_BIT;

    submit_info: VkSubmitInfo2;
    submit_info.waitSemaphoreInfoCount   = 1;
    submit_info.pWaitSemaphoreInfos      = *wait_semaphore_info;
    submit_info.commandBufferInfoCount   = 1;
    submit_info.pCommandBufferInfos      = *command_buffer_submit_info;
    submit_info.signalSemaphoreInfoCount = 1;
    submit_info.pSignalSemaphoreInfos    = *signal_semaphore_info;

    Check(vkQueueSubmit2(state.queue, 1, *submit_info, state.fences[state.frame_index]));

    state.rect_instance_buffers[state.frame_index].write_index = 0; // Reset buffer for reuse.

    state.frame_index = (state.frame_index + 1) % MAX_FRAMES_IN_FLIGHT;

    present_info: VkPresentInfoKHR;
    present_info.waitSemaphoreCount = 1;
    present_info.pWaitSemaphores    = *state.render_complete_semaphores[state.image_index];
    present_info.swapchainCount     = 1;
    present_info.pSwapchains        = *state.swapchain;
    present_info.pImageIndices      = *state.image_index;

    CheckSwapchain(vkQueuePresentKHR(state.queue, *present_info), *state.swapchain_out_of_date);
}

renderer_vulkan_draw :: (render_commands: [] Editor.Render_Command) {
    state := *renderer_state;
    if !state.frame_command_buffer {
        log_error("A frame has not been started. Start it with renderer_begin_frame().");
        return;
    }

    command_buffer := state.frame_command_buffer;

    color_attachment_info: VkRenderingAttachmentInfo;
    color_attachment_info.imageView                 = state.swapchain_image_views[state.image_index];
    color_attachment_info.imageLayout               = .VK_IMAGE_LAYOUT_ATTACHMENT_OPTIMAL;
    color_attachment_info.loadOp                    = .VK_ATTACHMENT_LOAD_OP_CLEAR;
    color_attachment_info.storeOp                   = .VK_ATTACHMENT_STORE_OP_STORE;
    color_attachment_info.clearValue.color._float32 = [0.0, 0.0, 0.2, 1.0];

    rendering_info: VkRenderingInfo;
    rendering_info.renderArea           = { extent = state.swapchain_extent } ;
    rendering_info.layerCount           = 1;
    rendering_info.colorAttachmentCount = 1;
    rendering_info.pColorAttachments    = *color_attachment_info;

    vkCmdBeginRendering(command_buffer, *rendering_info);

    current_pipeline: enum { NONE; COLOR; TEXT; TEXT_SUBPIXEL; } = .NONE;

    // TODO(jt): Each time we change a push constants or a pipeline, we have to flush and send new push constants.
    // The matrix part of the push constants doesn't change throughout the frame and the texture index could be part
    // of the instance data, if we went bindless. See :BindlessTextureIndex.
    push_constants: Push_Constants;
    // push_constants.projection_matrix = ; nocheckin
    push_constants.texture_index = 0;

    // We pick color_pipeline_layout, but all the pipelines have compatible push_constant layouts.
    vkCmdPushConstants(command_buffer, state.color_pipeline_layout, .VK_SHADER_STAGE_VERTEX_BIT,
                       0, size_of(Push_Constants), *push_constants);

    instance_buffer := *state.rect_instance_buffers[state.frame_index];
    instance_buffer_data_start_index := instance_buffer.write_index;

    // Bind the entire buffer once instead of rebinding it at various offsets. Draw commands will be doing the offsets.
    {
        bind_offset: u64 = 0;
        vkCmdBindVertexBuffers(command_buffer, 0, 1, *instance_buffer.buffer, *bind_offset);
    }

    // We call this at the end, and when a pipeline or texture changes. This is in theory for every command
    // we process, but in practice there should be ~5 state transitions.
    MaybeFlushRecordedInstances :: (scope := #scope_caller) #expand {
        if scope.current_pipeline != .NONE {
            count := scope.instance_buffer.write_index - scope.instance_buffer_data_start_index;
            if count > 0 {
                vkCmdDraw(scope.command_buffer,
                          6, cast(u32, count),
                          0, cast(u32, scope.instance_buffer_data_start_index));
            }
            
            scope.instance_buffer_data_start_index = scope.instance_buffer.write_index;
        }
    }

    for render_commands {
        if instance_buffer.write_index >= MAX_RECT_INSTANCES {
            break;
        }

        if #complete it.type == {
            case .DRAW_COLOR_RECT; {
                if current_pipeline != .COLOR {
                    MaybeFlushRecordedInstances();
                    
                    vkCmdBindPipeline(command_buffer, .VK_PIPELINE_BIND_POINT_GRAPHICS, state.color_pipeline);
                    // Unlike other transitions, we don't change the descriptor set and push constants here,
                    // because this pipeline doesn't read the changed data.

                    current_pipeline = .COLOR;
                }

                rect_instance := cast(*Rect_Instance, instance_buffer.allocation_info.pMappedData) + instance_buffer.write_index;
                rect_instance.rect         = { it.rect.x0, it.rect.y0, it.rect.x1, it.rect.y1 };
                rect_instance.texture_rect = {};
                rect_instance.color        = it.color;

                instance_buffer.write_index += 1;
            }
            
            case .DRAW_TEXT; {
                if push_constants.texture_index != it.texture_id {
                    MaybeFlushRecordedInstances();

                    push_constants.texture_index = it.texture_id;
                    // TODO(jt): See :BindlessTextureIndex.
                    vkCmdPushConstants(command_buffer, state.text_pipeline_layout, .VK_SHADER_STAGE_VERTEX_BIT,
                                       offset_of(Push_Constants, "texture_index"), size_of(type_of(Push_Constants.texture_index)), *push_constants.texture_index);
                }

                if current_pipeline != .TEXT {
                    MaybeFlushRecordedInstances();
                    
                    vkCmdBindPipeline(command_buffer, .VK_PIPELINE_BIND_POINT_GRAPHICS, state.text_pipeline);
                    // TODO(jt): Could we just bind this once? It requires a pipeline layout to bind, but maybe they are
                    // all compabible for purposes of binding this and we could just use any of them?
                    vkCmdBindDescriptorSets(command_buffer, .VK_PIPELINE_BIND_POINT_GRAPHICS, state.text_pipeline_layout, 0, 1, *state.texture_descriptor_set, 0, null);
                    // TODO(jt): See :BindlessTextureIndex.
                    vkCmdPushConstants(command_buffer, state.text_pipeline_layout, .VK_SHADER_STAGE_VERTEX_BIT,
                                       offset_of(Push_Constants, "texture_index"), size_of(type_of(Push_Constants.texture_index)), *push_constants.texture_index);

                    

                    current_pipeline = .TEXT;
                }

                rect_instance := cast(*Rect_Instance, instance_buffer.allocation_info.pMappedData) + instance_buffer.write_index;
                rect_instance.rect         = { it.rect.x0, it.rect.y0, it.rect.x1, it.rect.y1 };
                rect_instance.texture_rect = {};
                rect_instance.color        = it.color;

                instance_buffer.write_index += 1;
            }
            
            case .DRAW_TEXT_SUBPIXEL; {
                if push_constants.texture_index != it.texture_id {
                    MaybeFlushRecordedInstances();

                    push_constants.texture_index = it.texture_id;
                    // TODO(jt): See :BindlessTextureIndex.
                    vkCmdPushConstants(command_buffer, state.text_subpixel_pipeline_layout, .VK_SHADER_STAGE_VERTEX_BIT,
                                       offset_of(Push_Constants, "texture_index"), size_of(type_of(Push_Constants.texture_index)), *push_constants.texture_index);
                }

                if current_pipeline != .TEXT_SUBPIXEL {
                    MaybeFlushRecordedInstances();
                    
                    vkCmdBindPipeline(command_buffer, .VK_PIPELINE_BIND_POINT_GRAPHICS, state.text_subpixel_pipeline);
                    // TODO(jt): Could we just bind this once? It requires a pipeline layout to bind, but maybe they are
                    // all compabible for purposes of binding this and we could just use any of them?
                    vkCmdBindDescriptorSets(command_buffer, .VK_PIPELINE_BIND_POINT_GRAPHICS, state.text_subpixel_pipeline_layout, 0, 1, *state.texture_descriptor_set, 0, null);
                    // TODO(jt): See :BindlessTextureIndex.
                    vkCmdPushConstants(command_buffer, state.text_subpixel_pipeline_layout, .VK_SHADER_STAGE_VERTEX_BIT,
                                       offset_of(Push_Constants, "texture_index"), size_of(type_of(Push_Constants.texture_index)), *push_constants.texture_index);

                    current_pipeline = .TEXT_SUBPIXEL;
                }

                rect_instance := cast(*Rect_Instance, instance_buffer.allocation_info.pMappedData) + instance_buffer.write_index;
                rect_instance.rect         = { it.rect.x0, it.rect.y0, it.rect.x1, it.rect.y1 };
                rect_instance.texture_rect = {};
                rect_instance.color        = it.color;

                instance_buffer.write_index += 1;
            }
            
            case .SET_SCISSOR; {
                offset  := VkOffset2D.{ cast(s32, it.rect.x0), cast(s32, it.rect.y0) };
                extent  := VkExtent2D.{ cast(u32, it.rect.x1 - it.rect.x0), cast(u32, it.rect.y1 - it.rect.y0) };
                scissor := VkRect2D.{ offset, extent };
                vkCmdSetScissor(command_buffer, 0, 1, *scissor);
            }
        }
    }

    MaybeFlushRecordedInstances();

    vkCmdEndRendering(command_buffer);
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
MAX_TEXTURES       :: 32;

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
    textures:               [MAX_TEXTURES] Texture;
    texture_descriptors:    [MAX_TEXTURES] VkDescriptorImageInfo;

    // TODO(jt): If we could do dynamic blend state, we could be truly dynamic with just a single pipeline,
    // the texture id being a part of the instance data we send to the gpu. Unfortunately that would require
    // us to use VK_DYNAMIC_STATE_COLOR_BLEND_EQUATION_EXT, which would bump the baseline by a lot.
    color_pipeline_layout:         VkPipelineLayout;
    color_pipeline:                VkPipeline;
    text_pipeline_layout:          VkPipelineLayout;
    text_pipeline:                 VkPipeline;
    text_subpixel_pipeline_layout: VkPipelineLayout;
    text_subpixel_pipeline:        VkPipeline;

    frame_command_buffer:  VkCommandBuffer;
    frame_index: u64;
    image_index: u32;
}


// For pipeline layout compatibility reasons, all pipelines share the same push constants.
Push_Constants :: struct {
    projection_matrix: Matrix4;
    texture_index:     u32; // Possibly unused
}

Rect_Instance :: struct {
    rect:         Vector4;
    texture_rect: Vector4; // Possibly unused
    // TODO(jt): :BindlessTextureIndex Consider sending texture_index here and be truly bindless?
    // Do this if we can enable some bounds checking or buffer robustness.
    color:        Vector4;
}

Instance_Buffer :: struct {
    buffer:          VkBuffer;
    allocation:      VmaAllocation;
    allocation_info: VmaAllocationInfo;

    write_index: s64; // Counts in instances, not bytes. Reset before reuse.
}

Texture :: struct {
    occupied: bool;
    
    format: VkFormat;
    width:  u32;
    height: u32;
    
    image:      VkImage;
    allocation: VmaAllocation;
}

Check :: (result: VkResult) #expand {
    // nocheckin decide what to do here
    if result != .VK_SUCCESS {
        log_error("Vulkan returned error: %", result);
    }
}

CheckInit :: (result: VkResult) #expand {
    if result != .VK_SUCCESS {
        log_error("Vulkan returned error: %", result);
        return,invoker false;
    }
}

CheckSwapchain :: (result: VkResult, out_of_date: *bool) #expand {
    if result == .VK_ERROR_OUT_OF_DATE_KHR || result == .VK_SUBOPTIMAL_KHR {
        out_of_date.* = true;
    } else if result != .VK_SUCCESS {
        log_error("Vulkan returned error: %", result);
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
