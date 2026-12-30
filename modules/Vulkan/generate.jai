//
// This is our adapted version of the modules/Vulkan generate.jai from the Secret Beta, updated to spec v1.4.372.
// Original version is MIT License - Copyright (c) 2022 Hamad Almamari. Also some loader inspiration taken from
// osor_vulkan (https://codeberg.org/osor_io/osor_vulkan).
//
// This file got more complicated as it took on the responsibility of generating a Vulkan loader, because we OMIT_FROM_OUTPUT
// all functions and essentially print them ourselves. (We do this differently for Vulkan and VMA.)
//
// If you want to generate the bindings again, download the headers from https://github.com/KhronosGroup/Vulkan-Headers
// and replace the includes in the source directory here. You can remove a lot of stuff from the official headers:
// the C++ things (.cppm, .hpp), vulkan_beta.h, vulkan_icd.h, vulkan_layer.h, header files for platforms you don't need...
//
// The current headers are checked into version control. Also, have a look at :VkBindingsUpdate to see what else you may need to modify.
//
// Apart from bindings, we also generate a dynamic loader, and (optionally) compile and generate bindings to VMA.
// The loader is currently not optional, so poeple have to call the loader functions for stuff to work. The benefit
// of this is that you don't link against Vulkan at load time at all.
//
// Usage:
//
// jai generate.jai [- [-compile_vma] [-generate_vma_bindings]]
//

#import "Compiler";
#import "Basic";
#import "String";
#import "Hash_Table";
#import "File";
#import "Process";
#import "BuildCpp";

BG :: #import "Bindings_Generator";

// Change to false, if you need to debug this.
AT_COMPILE_TIME :: true;

VULKAN_PATH :: "source/vulkan";
VMA_PATH    :: "source/vma/vk_mem_alloc.cpp";

#if AT_COMPILE_TIME {
    #run {
        options := get_build_options();
        if !generate_bindings(options.compile_time_command_line) {
            compiler_set_workspace_status(.FAILED);
        }

        set_build_options_dc({ do_output = false });
    }
} else {
    #import "System";

    main :: () {
        set_working_directory(path_strip_filename(get_path_of_running_executable()));
        if !generate_bindings(get_command_line_arguments()) {
            exit(1);
        }
    }
}

// These are defined manually in module.jai, because otherwise Bindings_Generator would output them as unhardened constants.
// As the vulkan spec grows, we might want to manually define more stuff. :VkBindingsUpdate
DECLARATIONS_TO_OMIT :: string.[
    "VK_NULL_HANDLE",
    "VK_TRUE",
    "VK_FALSE",
    "VK_WHOLE_SIZE",
    "VK_ATTACHMENT_UNUSED",
    "VK_QUEUE_FAMILY_IGNORED",
    "VK_REMAINING_ARRAY_LAYERS",
    "VK_REMAINING_MIP_LEVELS",
    "VK_SUBPASS_EXTERNAL",
    "VK_MAX_PHYSICAL_DEVICE_NAME_SIZE",
    "VK_UUID_SIZE",
    "VK_MAX_MEMORY_TYPES",
    "VK_MAX_MEMORY_HEAPS",
    "VK_MAX_EXTENSION_NAME_SIZE",
    "VK_MAX_DESCRIPTION_SIZE",
];

Structure_Type_Exception :: struct {
    struct_name: string;
    enum_name:   string;
}

// For convenience, the bindings try to initialize the sType field of structs based on the struct name.
// get_structure_type_default_value_from_struct_name attempts to do this automatically, but the convention
// sometimes isn't exactly machine translatable. See STRUCTURE_TYPE_EXCEPTIONS and STRUCTURE_TYPE_NAME_PART_OVERRIDES.

// Here is the list of things we completely override. :VkBindingsUpdate
STRUCTURE_TYPE_EXCEPTIONS :: Structure_Type_Exception.[
    { "VkPhysicalDeviceVulkan11Features",     "PHYSICAL_DEVICE_VULKAN_1_1_FEATURES" },
    { "VkPhysicalDeviceVulkan11Properties",   "PHYSICAL_DEVICE_VULKAN_1_1_PROPERTIES" },
    { "VkPhysicalDeviceVulkan12Features",     "PHYSICAL_DEVICE_VULKAN_1_2_FEATURES" },
    { "VkPhysicalDeviceVulkan12Properties",   "PHYSICAL_DEVICE_VULKAN_1_2_PROPERTIES" },
    { "VkPhysicalDeviceVulkan13Features",     "PHYSICAL_DEVICE_VULKAN_1_3_FEATURES" },
    { "VkPhysicalDeviceVulkan13Properties",   "PHYSICAL_DEVICE_VULKAN_1_3_PROPERTIES" },
    { "VkPhysicalDeviceVulkan14Features",     "PHYSICAL_DEVICE_VULKAN_1_4_FEATURES" },
    { "VkPhysicalDeviceVulkan14Properties",   "PHYSICAL_DEVICE_VULKAN_1_4_PROPERTIES" },
];

Structure_Type_Override :: struct {
    automatic_enum_name_part: string;
    override_enum_name_part:  string;
}

// Here is a list of name parts we replace after our primitive parsing process. The table must be sorted so suffixes
// come after the thing they are a suffix of. This is a very fragile approach that will break down once the Vulkan spec
// stops abiding its own subtle naming rules, but for now it seems to work and covers what would otherwise be 100+ naming exceptions.
// Always check manually that the generator reported no error "Could not find VkStructureType enum value for...".
//
// :VkBindingsUpdate
//
// TODO(jt): @Cleanup Sort this with a run directive, so we don't need to order stuff manually?
STRUCTURE_TYPE_OVERRIDES :: Structure_Type_Override.[
    { "UINT_8",      "UINT8" },
    { "INT_8",       "INT8" }, // Must come after UINT8
    { "INT_64",      "INT64" },
    { "FLOAT_8",     "FLOAT8" },
    { "FLOAT_16",    "FLOAT16" },

    { "8_BIT",       "8BIT" },
    { "16_BIT",      "16BIT" },
    // NOT 64_BIT, because they changed their mind

    { "RGBA_10_X_6", "RGBA10X6"},
    { "ASTCHDR",     "ASTC_HDR" },

    { "H_264",       "H264" },
    { "H_265",       "H265" },
    { "AV_1",        "AV1" },
    { "VP_9",        "VP9" },

    { "WIN_32",      "WIN32" },
    { "D_3_D_12",    "D3D12" },

    { "2_D",         "2D" },
    { "3_D",         "3D" }, // Must come after D3D12

    { "AABBNV",      "AABB_NV" },
];

generate_bindings :: (args: [] string) -> bool {
    compile_vma           := array_find(args, "-compile_vma");
    generate_vma_bindings := array_find(args, "-generate_vma_bindings");
    os_target             := OS;
    cpu_target            := CPU;

    vulkan_include        := VULKAN_PATH;

    if compile_vma {
        log("Compiling VMA");

        if os_target == {
            case .WINDOWS; {
                success := build_cpp_static_lib(
                    "windows/libvma", VMA_PATH,
                    extra = [
                        "/DVK_NO_PROTOTYPES", // So that VMA doesn't try to link against Vulkan functions at load time.
                        "/I", vulkan_include,
                        "/DVMA_IMPLEMENTATION",
                        "/DNDEBUG",
                    ],
                    debug = false,
                );

                if !success {
                    log_error("Failed to compile VMA");
                    return false;
                }
            }

            case .MACOS; {
                success := build_cpp_static_lib(
                    "macos/libvma", VMA_PATH,
                    extra = [
                        "-DVK_NO_PROTOTYPES", // So that VMA doesn't try to link against Vulkan functions at load time.
                        "-I", vulkan_include,
                        "-DVMA_IMPLEMENTATION",
                        "-DNDEBUG",
                        "-fno-exceptions", "-fno-rtti",
                        "-mmacos-version-min=11.0", // Support older macOS versions, 11.0 is the earliest with arm64 support
                    ],
                    debug = false,
                );

                if !success {
                    log_error("Failed to compile VMA");
                    return false;
                };
            }

            case;  assert(false);
        }
    }

    output_filename: string;
    if os_target == {
        case .WINDOWS;  output_filename = ifx generate_vma_bindings then "bindings_windows_with_vma.jai" else "bindings_windows.jai";
        case .MACOS;    output_filename = ifx generate_vma_bindings then "bindings_macos_with_vma.jai"   else "bindings_macos.jai";
        case;           assert(false);
    }

    options: BG.Generate_Bindings_Options;
    options.os = os_target;
    options.cpu = cpu_target;
    if os_target == {
        case .WINDOWS; {
            array_add(*options.extra_clang_arguments, "-x", "c",);                    // Lang C
            array_add(*options.extra_clang_arguments, "-DWIN32_LEAN_AND_MEAN");       // Exclude extra stuff from <windows.h>
            array_add(*options.extra_clang_arguments, "-DVK_USE_PLATFORM_WIN32_KHR"); // #include <windows.h>" and "vulkan_win32.h"
        }
        case .MACOS; {
            // TODO(jt): Also support KosmicKrisp in addition to MoltenVK.
            array_add(*options.extra_clang_arguments, "-DVK_USE_PLATFORM_METAL_EXT"); // #include "vulkan_metal.h"
        }
        case .LINUX;  assert(false); // TODO(jt): Linux!
        case;         assert(false);
    }

    array_add(*options.include_paths, vulkan_include);
    array_add(*options.source_files, tprint("%/vulkan/vulkan.h", vulkan_include));
    if generate_vma_bindings {
        array_add(*options.source_files, VMA_PATH);
    }

    // Don't generate library declaration for vulkan, because we do our own loading.
    // This also drops the library declaration for vma, which we add manually in module.jai. See :ManualLibVMA.
    options.generate_library_declarations = false;

    options.log_stripped_declarations = false;
    options.generate_compile_time_struct_checks = false;

    visitor_data := New(Visitor_Userdata);

    options.visitor_with_data = visitor;
    options.visitor_data      = visitor_data;

    builder, success := BG.generate_bindings(options, log_results = true);

    if !success {
        return false;
    }
    
    append(*builder, "\n#scope_export\n\n");
    
    if generate_vma_bindings {
        log("Printing % VMA functions", visitor_data.vma_functions.count);
        for visitor_data.vma_functions {
            print_function_declaration(*builder, it, "libvma");
            append(*builder, "\n");
        }
        append(*builder, "\n\n");
    }

    log("Printing loader tables for % global functions, % instance functions and % device functions",
        visitor_data.global_functions.count,
        visitor_data.instance_functions.count,
        visitor_data.device_functions.count);


    append(*builder, "using _vulkan_global_functions: Vulkan_Global_Functions;\n");
    append(*builder, "Vulkan_Global_Functions :: struct #type_info_no_size_complaint {\n");
    for visitor_data.global_functions {
        print(*builder, "    %1: PFN_%1;\n", it.function_name);
    }
    append(*builder, "}\n\n");

    append(*builder, "using _vulkan_instance_functions: Vulkan_Instance_Functions;\n");
    append(*builder, "Vulkan_Instance_Functions :: struct #type_info_no_size_complaint {\n");
    for visitor_data.instance_functions {
        print(*builder, "    %1: PFN_%1;\n", it.function_name);
    }
    append(*builder, "}\n\n");

    append(*builder, "using _vulkan_device_functions: Vulkan_Device_Functions;\n");
    append(*builder, "Vulkan_Device_Functions :: struct #type_info_no_size_complaint {\n");
    for visitor_data.device_functions {
        print(*builder, "    %1: PFN_%1;\n", it.function_name);
    }
    append(*builder, "}\n\n");

    success = write_entire_file(output_filename, *builder);
    if !success {
        log_error("Could not write generated output to '%'\n", output_filename);
        return false;
    }

    log("\nOK! generated '%'\n", output_filename);
    return true;
}

Vulkan_Function :: struct {
    function_name: string;
    return_type_name: string;

    parameter_names:      [] string;
    parameter_type_names: [] string;
}

Visitor_Userdata :: struct {
    declaration_of_vk_structure_type: *BG.Enum;
    declarations_of_flag_bits_enums:  Table(string, *BG.Enum);

    global_functions:   [..] Vulkan_Function;
    instance_functions: [..] Vulkan_Function;
    device_functions:   [..] Vulkan_Function;
    vma_functions:      [..] Vulkan_Function;
}

visitor :: (decl: *BG.Declaration, parent_decl: *BG.Declaration, _userdata: *void) -> BG.Declaration_Visit_Result {
    userdata: *Visitor_Userdata = _userdata;

    // BG will set its own Pool that it frees as the context allocator. We reset back to the default allocator here,
    // so that stuff we allocate in the visitor survives after BG finishes.
    push_allocator(context.default_allocator);

    // Omit header definitions (ex: VULKAN_H_)
    if decl.kind == .MACRO_DEFINITION && ends_with(decl.name, "_H_") {
        decl.decl_flags |= .OMIT_FROM_OUTPUT;
        return .STOP;
    }

    if !parent_decl && array_find(DECLARATIONS_TO_OMIT, decl.name) {
        decl.decl_flags |= .OMIT_FROM_OUTPUT;
        return .STOP;
    }

    // Store function definitions for loader code, but do NOT emit these. Process VMA functions normally.
    if decl.kind == .FUNCTION && !begins_with(decl.name, "vma") {
        do_emit_loader_definition := true;

        f: Vulkan_Function;
        f.function_name    = copy_string(decl.name);
        f.return_type_name = sprint_type(decl.type.type_of_function.return_type);

        parameter_names: [..] string;
        parameter_type_names: [..] string;
        for arg_decl, arg_decl_index: decl.type.type_of_function.arguments {
            arg_name      := copy_string(arg_decl.name);
            arg_type_name := sprint_type(arg_decl.type);

            if !arg_type_name {
                log_error("Failed to find type for arg % for %", arg_decl_index, decl.name);
                do_emit_loader_definition = false;
            }

            array_add(*parameter_names, arg_name);
            array_add(*parameter_type_names, arg_type_name);
        }

        f.parameter_names      = parameter_names;
        f.parameter_type_names = parameter_type_names;

        if !f.return_type_name.count {
            log_error("Failed to find return type for %", decl.name);
            do_emit_loader_definition = false;
        }

        if do_emit_loader_definition {
            // TODO(jt): The split between global/instance/device functions may not be completely correct according to the spec. Audit!
            if f.function_name == "vkGetInstanceProcAddr" {
                array_add(*userdata.global_functions, f); // Need a global function to load instance functions
            } else if f.function_name == "vkGetDeviceProcAddr" {
                array_add(*userdata.instance_functions, f); // Need an instance function to load device functions
            } else if f.parameter_type_names.count {
                first_parameter := f.parameter_type_names[0];
                if first_parameter == {
                    case "VkInstance";        array_add(*userdata.instance_functions, f);
                    case "VkPhysicalDevice";  array_add(*userdata.instance_functions, f);
                    case "VkDevice";          array_add(*userdata.device_functions, f);
                    case "VkQueue";           array_add(*userdata.device_functions, f);
                    case "VkCommandBuffer";   array_add(*userdata.device_functions, f);
                    case;                     array_add(*userdata.global_functions, f);
                }
            } else {
                array_add(*userdata.global_functions, f);
            }
        } else {
            log_error("Not emitting loader definition for %", f.function_name);
        }
        
        decl.decl_flags |= .OMIT_FROM_OUTPUT; // We'll be outputting this ourselves in loader tables.
        return .STOP;
    }
    
    // :ManualLibVMA
    //
    // We don't want to link against the vulkan import library when compiling VMA. This means we do not tell BG about any libraries,
    // but then we have to print bindings to VMA ourselves, because BG doesn't know the #library declaration for it.
    if decl.kind == .FUNCTION && begins_with(decl.name, "vma") {
        do_emit_declaration := true;

        f: Vulkan_Function;
        f.function_name    = copy_string(decl.name);
        f.return_type_name = sprint_type(decl.type.type_of_function.return_type);

        parameter_names: [..] string;
        parameter_type_names: [..] string;
        for arg_decl, arg_decl_index: decl.type.type_of_function.arguments {
            arg_name      := copy_string(arg_decl.name);
            arg_type_name := sprint_type(arg_decl.type);

            if !arg_type_name {
                log_error("Failed to find type for arg % for %", arg_decl_index, decl.name);
                do_emit_declaration = false;
            }

            array_add(*parameter_names, arg_name);
            array_add(*parameter_type_names, arg_type_name);
        }

        f.parameter_names      = parameter_names;
        f.parameter_type_names = parameter_type_names;

        if !f.return_type_name.count {
            log_error("Failed to find return type for %", decl.name);
            do_emit_declaration = false;
        }
        
        if do_emit_declaration {
            array_add(*userdata.vma_functions, f);
        } else {
            log_error("Not emitting declaration for %", f.function_name);  
        }

        decl.decl_flags |= .OMIT_FROM_OUTPUT; // We'll be outputting this ourselves.
        return .STOP;
    }

    if decl.kind == .ENUM {
        enum_decl := cast(*BG.Enum, decl);
        if enum_decl.name == "VkStructureType" {
            userdata.declaration_of_vk_structure_type = enum_decl; // Save for later
        }

        if enum_decl.type && decl.name != "VkResult" {
            if enum_decl.type.size == {
                case 1;  enum_decl.type = context.generator.type_def_u8;
                case 2;  enum_decl.type = context.generator.type_def_u16;
                case 4;  enum_decl.type = context.generator.type_def_u32;
                case 8;  enum_decl.type = context.generator.type_def_u64;
            }
        }

        if contains(decl.name, "FlagBits") {
            enum_decl.flags |= .IS_ENUM_FLAGS;
            enum_decl.flags |= .VALUES_IN_HEX;

            // Remember this so we can replace the generic VkFlags aliases with the actual enum_flag's type below. See :VkFlagsReplacement
            table_add(*userdata.declarations_of_flag_bits_enums, decl.name, enum_decl);
        }
    }

    // :VkFlagsReplacement
    //
    // The header defines flags both in a typesafe and untypesafe way. For intance, there is both
    // VkRenderPassCreateFlagBits and VkRenderPassCreateFlags, where the former is an enum and the latter
    // a typedef to VkFlags (which is a typedef to uint32_t). Parameters and struct fields are then
    // typed loosely, with the generic VkFlags.
    //
    // Here we tighten the type of the latter, if we have already seen a related enum definition. When we see:
    //
    //   typedef VkFlags VkRenderPassCreateFlags;
    //
    // we generate
    //
    //   VkRenderPassCreateFlags :: VkRenderPassCreateFlagBits;
    //
    // instead of
    //
    //   VkRenderPassCreateFlags :: VkFlags;
    //
    // Unfortunately, VkFlags64 are not defined as enums (for C portability reasons?), so we can't do the same there.
    //
    if decl.kind == .TYPEDEF && decl.type.type_of_typedef && decl.type.type_of_typedef.name == "VkFlags" {
        flags_name := replace(decl.name, "Flags", "FlagBits");
        found, enum_decl := table_find(*userdata.declarations_of_flag_bits_enums, flags_name);
        if found {
            type := New(BG.CType);
            type.type_of_enum = enum_decl;
            type.size = enum_decl.type.size;
            decl.type = type;
        }
    }

    // Set the default value for sType.
    if parent_decl && parent_decl.kind == .STRUCT
    && parent_decl.name != "VkBaseInStructure" && parent_decl.name != "VkBaseOutStructure"
    && decl.kind == .DECLARATION && decl.name == "sType"
    {
        enum_value_name := get_structure_type_default_value_from_struct_name(parent_decl.name);
        enum_value: *BG.Declaration;
        for userdata.declaration_of_vk_structure_type.enumerates {
            if it.output_name == enum_value_name {
                enum_value = it;
                break;
            }
        }

        if enum_value {
            literal := New(BG.Literal);
            literal.literal_kind = .ENUM;
            literal.enum_type = userdata.declaration_of_vk_structure_type;
            literal.enum_value = enum_value;
            decl.expression = literal;
        } else {
            log_error("Could not find VkStructureType enum value for %, we were looking for %", parent_decl.name, enum_value_name);
        }
    }

    return .RECURSE;
}

get_structure_type_default_value_from_struct_name :: (name: string) -> string {
    assert(name.count >= 3);

    is_upper :: (byte: u8) -> bool {
        return byte >= #char "A" && byte <= #char "Z";
    }

    is_num :: (byte: u8) -> bool {
        return byte >= #char "0" && byte <= #char "9";
    }

    for STRUCTURE_TYPE_EXCEPTIONS {
        if it.struct_name == name {
            return it.enum_name;
        }
    }

    builder: String_Builder;
    append(*builder, name[2]);
    for i: 3..name.count - 1 {
        if is_upper(name[i]) {
            is_first_uppercase       := !is_upper(name[i - 1]);
            is_end_of_uppercase_word := i != name.count - 1 && !is_upper(name[i + 1]) && !is_num(name[i + 1]);

            if (is_first_uppercase || is_end_of_uppercase_word) {
                append(*builder, #char "_");
            }

            append(*builder, name[i]);
        } else if is_num(name[i]) {
            if !is_num(name[i - 1]) {
                append(*builder, #char "_");
            }

            append(*builder, name[i]);
        } else {
            append(*builder, to_upper(name[i]));
        }
    }

    stype_enum_name := builder_to_string(*builder);
    for STRUCTURE_TYPE_OVERRIDES {
        found_index := find_index_from_left(stype_enum_name, it.automatic_enum_name_part);
        if found_index != -1 {
            stype_enum_name = replace(stype_enum_name, it.automatic_enum_name_part, it.override_enum_name_part);
        }
    }

    return stype_enum_name;
}

print_function_declaration :: (b: *String_Builder, f: Vulkan_Function, foreign_library: string) {
    if f.parameter_names.count != f.parameter_type_names.count {
        log_error("Mismatching parameter counts: % == %", f.parameter_names.count, f.parameter_type_names.count);
        return;
    }

    append(b, f.function_name);

    append(b, " :: (");
    first := true;
    for 0..f.parameter_names.count - 1 {
        if !first {
            append(b, ", ");
        }

        append(b, BG.avoid_reserved_names(f.parameter_names[it]));
        append(b, ": ");
        append(b, f.parameter_type_names[it]);

        first = false;
    }
    append(b, ")");

    if f.return_type_name != "void" {
        append(b, " -> ");
        append(b, f.return_type_name);
    }
    
    if foreign_library.count {
        print(b, " #foreign %", foreign_library);
    }

    append(b, ";");
}

sprint_type :: (type: *BG.CType) -> /* context.allocator */ string {
    type_name: string;

    if type.flags & .VOID {
        type_name = "void";
    } else if type.pointer_to {
        type_name = sprint("*%", sprint_type(type.pointer_to));
    } else if type.number_flags {
        nf := type.number_flags;
        if nf & .FLOAT {
            if nf & ._32BIT {
                type_name = "float32";
            } else if nf & ._64BIT {
                type_name = "float64";
            }
        } else if nf & .SIGNED {
            if nf & ._8BIT {
                type_name = "s8";
            } else if nf & ._16BIT {
                type_name = "s16";
            } else if nf & ._32BIT {
                type_name = "s32";
            } else if nf & ._64BIT {
                type_name = "s64";
            }
        } else {
            if nf & ._8BIT {
                type_name = "u8";
            } else if nf & ._16BIT {
                type_name = "u16";
            } else if nf & ._32BIT {
                type_name = "u32";
            } else if nf & ._64BIT {
                type_name = "u64";
            }
        }
    } else if type.type_of_typedef {
        // Copy, because we may need this string after Bindings_Generator finishes and frees its memory.
        type_name = copy_string(type.type_of_typedef.name);
    }

    return type_name;
}
