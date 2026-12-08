Inline_Array :: struct (T: Type, capacity: s64) {
    // TODO(jt): Do something smart about the type of count, e.g. if T is u8
    // (smaller alignment) and capacity is low enough, we don't have to use all of s64.
    count: s64;
    array: [capacity] T;
}

inline_array_view :: (inline_array: Inline_Array, index: s64) -> [] Inline_Array.T {
    return inline inline_array_view(inline_array, index, inline_array.count - index);
}

inline_array_view :: (inline_array: Inline_Array, index: s64, count: s64) -> [] Inline_Array.T {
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

inline_array_resize :: (inline_array: *Inline_Array, new_count: s64, $initialize := true) {
    assert(new_count <= inline_array.capacity);
    
    old_count := inline_array.count;
    if new_count > old_count {
        inline_array.count = new_count;
        #if initialize {
            ini :: initializer_of(Inline_Array.T);
            #if ini {
                for old_count..new_count - 1 {
                    ini(*inline_array.array[it]);
                }
            } else {
                memset(inline_array.array.data + old_count, 0, (new_count - old_count) * size_of(Inline_Array.T));
            }
        }
    }
}

inline_array_add :: (inline_array: *Inline_Array, item: Inline_Array.T) {
    assert(inline_array.count < inline_array.capacity);
    inline_array.array[inline_array.count] = item;
    inline_array.count += 1;
}

inline_array_add :: (inline_array: *Inline_Array, to_append: ..Inline_Array.T) {
    new_count := inline_array.count + to_append.count;
    assert(new_count <= inline_array.capacity);
    
    memcpy(inline_array.array.data + inline_array.count, to_append.data, to_append.count + size_of(Inline_Array.T));
    inline_array.count = new_count;
}

inline_array_add :: (inline_array: *Inline_Array) -> *Inline_Array.T {
    assert(inline_array.count < inline_array.capacity);
    
    result := inline_array.array.data + inline_array.count;
    
    ini :: initializer_of(T);
    #if ini {
        ini(result);
    } else {
        memset(result, 0, size_of(Inline_Array.T));
    }
    
    inline_array.count += 1;
    return result;
}

// TODO(jt): Add inline_array_add_if_there_is_space or something like that.

inline_array_add_if_unique :: (inline_array: *Inline_Array, item: Inline_Array.T, $compare: (Inline_Array.T, Inline_Array.T) -> bool = null) -> added: bool, index: s64 {
    found, index := inline_array_find(inline_array, item, compare);
    if found {
        return false, index;
    }
    
    inline_array_add(inline_array, item);
    return true, inline_array.count - 1;
}

inline_array_insert_at :: (inline_array: *Inline_Array, item: Inline_Array.T, index: s64) {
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

inline_array_find :: (inline_array: Inline_Array, item: Inline_Array.T, $compare: (Inline_Array.T, Inline_Array.T) -> bool = null) -> bool, s64 {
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

operator *[] :: (inline_array: *Inline_Array, index: s64) -> *Inline_Array.T {
    assert(index >= 0 && index < inline_array.count);
    result := *inline_array.array[index];
    return result;
}