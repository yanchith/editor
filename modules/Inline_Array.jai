// A fixed array and count with a resizeable array interface.
//
// Sometimes I wonder if it should exist, but then I find manual re-implementations
// here and there, so maybe it should.

#module_parameters(ENABLE_ASSERTS := true);

Inline_Array :: struct (T: Type, C: s64) {
    capacity :: C;
    
    // TODO(jt): Do something smart about the type of count, e.g. if T is u8
    // (smaller alignment) and capacity is low enough, we don't have to use all of s64.
    count: s64;
    array: [capacity] T;
}

inline_array_view :: (inline_array: Inline_Array($T, $C)) -> [] T {
    return inline inline_array_view(inline_array, 0, inline_array.count);
}

inline_array_view :: (inline_array: Inline_Array($T, $C), index: s64) -> [] T {
    return inline inline_array_view(inline_array, index, inline_array.count - index);
}

inline_array_view :: (inline_array: Inline_Array($T, $C), index: s64, count: s64) -> [] T {
    assert(index >= 0);
    assert(count >= 0);
    if index >= inline_array.count {
        return [];
    }
    
    if index + count > inline_array.count {
        count = inline_array.count - index;
    }
    
    result: [] T = ---;
    result.data = inline_array.array.data + index;
    result.count = count;
    
    return result;
}

inline_array_reset :: (inline_array: *Inline_Array) {
    inline_array.count = 0;
}

inline_array_resize :: (inline_array: *Inline_Array($T, $C), new_count: s64, $initialize := true) {
    assert(new_count <= inline_array.capacity);
    
    old_count := inline_array.count;
    if new_count > old_count {
        inline_array.count = new_count;
        #if initialize {
            ini :: initializer_of(T);
            #if ini {
                for old_count..new_count - 1 {
                    ini(*inline_array.array[it]);
                }
            } else {
                memset(inline_array.array.data + old_count, 0, (new_count - old_count) * size_of(T));
            }
        }
    }
}

inline_array_maybe_add :: (inline_array: *Inline_Array($T, $C), item: T) {
    if inline_array.count < inline_array.capacity {
        inline_array.array[inline_array.count] = item;
        inline_array.count += 1;
    }
}

inline_array_add :: (inline_array: *Inline_Array($T, $C), item: T) {
    assert(inline_array.count < inline_array.capacity);
    inline_array.array[inline_array.count] = item;
    inline_array.count += 1;
}

inline_array_add :: (inline_array: *Inline_Array($T, $C), to_append: ..T) {
    new_count := inline_array.count + to_append.count;
    assert(new_count <= inline_array.capacity);
    
    memcpy(inline_array.array.data + inline_array.count, to_append.data, to_append.count + size_of(T));
    inline_array.count = new_count;
}

inline_array_add :: (inline_array: *Inline_Array($T, $C)) -> *T {
    assert(inline_array.count < inline_array.capacity);
    
    result := inline_array.array.data + inline_array.count;
    
    ini :: initializer_of(T);
    #if ini {
        ini(result);
    } else {
        memset(result, 0, size_of(T));
    }
    
    inline_array.count += 1;
    return result;
}

inline_array_add_if_unique :: (inline_array: *Inline_Array($T, $C), item: T, $compare: (T, T) -> bool = null) -> added: bool, index: s64 {
    found, index := inline_array_find(inline_array, item, compare);
    if found {
        return false, index;
    }
    
    inline_array_add(inline_array, item);
    return true, inline_array.count - 1;
}

inline_array_insert_at :: (inline_array: *Inline_Array($T, $C), item: T, index: s64) {
    assert(index >= 0);
    assert(index <= inline_array.count);
    assert(inline_array.count < inline_array.capacity);
    
    inline_array.count += 1;
    
    i := inline_array.count - 1;
    while i > index {
        inline_array.array[i] = inline_array.array[i - 1];
        i -= 1;
    }
    
    inline_array.array[index] = item;
}

// TODO(jt): Add inline_array_unordered_remove_by_value
// TODO(jt): Add inline_array_unordered_remove_by_index
// TODO(jt): Add inline_array_ordered_remove_by_value
// TODO(jt): Add inline_array_ordered_remove_by_index

inline_array_find :: (inline_array: Inline_Array($T, $C), item: T, $compare: (T, T) -> bool = null) -> bool, s64 {
    // We could do array_find(inline_array_view()), but then we'd have to depend on Basic. Hmm.
    #if compare {
        for 0..inline_array.count - 1 {
            if compare(inline_array.array[it], item) {
                return true, it;
            }
        }
    } else {
        for 0..inline_array.count - 1 {
            if inline_array.array[it] == item {
                return true, it;
            }
        }
    }
    
    return false, -1;
}

for_expansion :: (inline_array: *Inline_Array, body: Code, flags: For_Flags, iterators: Scope, body_scope: Scope) #expand {
    REVERSE :: cast(bool, flags & .REVERSE);
    POINTER :: cast(bool, flags & .POINTER);

    array := inline_array_view(inline_array);
    
    for <=REVERSE *=POINTER it, it_index: array {
        #scope_bind(iterators)(it, it_index);
        #insert,scope(body_scope) body;
    }
}

operator *[] :: (inline_array: *Inline_Array($T, $C), index: s64) -> *T {
    assert(index >= 0 && index < inline_array.count);
    result := *inline_array.array[index];
    return result;
}

#scope_file

#if ENABLE_ASSERTS {
    // Taken from modules/Basic, but we do not support format args, as that would mean we depend on Basic.tprint.
    assert :: (arg: bool, message := "", loc := #caller_location) #no_debug #expand {
        if !arg && assert_helper(message, loc) then debug_break();
    }

    assert_helper :: (message := "", loc := #caller_location) -> bool {
        // Avoid infinite loops.
        if context.handling_assertion_failure {
            return false;
        }

        context.handling_assertion_failure = true;
        should_break := context.assertion_failed(loc, message);
        context.handling_assertion_failure = false;

        return should_break;
    }
} else {
    assert :: (#discard arg: bool, #discard message := "", #discard loc := #caller_location) #expand {}
}
