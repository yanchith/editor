Block :: struct {
    loc0: Text_Location;
    loc1: Text_Location;

    open_paren_char:  u32;
    close_paren_char: u32;

    indentation_flags: Indentation_Flags;
    indentation_level: s64;          // Always filled in
    indentation_level_prefixed: s64; // Zero if not PREFIXED_OPEN
    indentation_level_hanging: s64;  // Zero if not HANGING

    parent_index:       s64 = -1;
    first_child_index:  s64 = -1;
    next_sibling_index: s64 = -1;

    Indentation_Flags :: enum_flags u32 {
        NONE :: 0;

        PREFIXED_OPEN  :: 0x01; // The opening paren has text before it, e.g. 'for {'.
        PREFIXED_CLOSE :: 0x02; // The closing paren has text before it.
        HANGING        :: 0x04; // Casey-style block, e.g. 'hwnd = CreateWindowExW(0,' (continues on the next line).
    }
}

// TODO(jt): @Speed When we indent the entirety of a 10000-line document, this takes ~8 seconds. Even if
// we SIMD this, it will traverse the whole document contents too many times. We need an incremental
// version, or perhaps some cooperative version that can work well with indenting large regions.
//
// TODO(jt): @Speed For documents above ~2MB, this also causes us to miss frames for every edit.
// The problem is 2MB isn't really that large. This needs to become 10x faster AND we should also
// think about doing an incremental thing.
update_blocks :: (document: *Document) {
    ProfileZone("update_blocks");

    sanity_assert(document != null);
    if document == null {
        return;
    }

    array_reset_keeping_memory(*document.blocks);

    if document.buffer.binary_mode                         return;
    if document.buffer.gb.count > INDENTATION_CUTOFF_SIZE  return;

    if #complete document.lang == {
        case .TEXT; {
            _update_blocks(document, TEXT_INDENTATION_PAREN_PAIRS,
                           "",
                           "", "", false,
                           "", "", "");
        }
        case .C; {
            _update_blocks(document, LANG_C_INDENTATION_PAREN_PAIRS,
                           LANG_C_LINE_COMMENT,
                           LANG_C_BLOCK_COMMENT_START, LANG_C_BLOCK_COMMENT_END, LANG_C_BLOCK_COMMENTS_CAN_NEST,
                           LANG_C_CHAR, LANG_C_SINGLE_LINE_STRING, LANG_C_MULTI_LINE_STRING);
        }
        case .CSHARP; {
            _update_blocks(document, LANG_CSHARP_INDENTATION_PAREN_PAIRS,
                           LANG_CSHARP_LINE_COMMENT,
                           LANG_CSHARP_BLOCK_COMMENT_START, LANG_CSHARP_BLOCK_COMMENT_END, LANG_CSHARP_BLOCK_COMMENTS_CAN_NEST,
                           LANG_CSHARP_CHAR, LANG_CSHARP_SINGLE_LINE_STRING, LANG_CSHARP_MULTI_LINE_STRING);
        }
        case .JAI; {
            _update_blocks(document, LANG_JAI_INDENTATION_PAREN_PAIRS,
                           LANG_JAI_LINE_COMMENT,
                           LANG_JAI_BLOCK_COMMENT_START, LANG_JAI_BLOCK_COMMENT_END, LANG_JAI_BLOCK_COMMENTS_CAN_NEST,
                           LANG_JAI_CHAR, LANG_JAI_SINGLE_LINE_STRING, LANG_JAI_MULTI_LINE_STRING);
        }
        case .GLSL; {
            _update_blocks(document, LANG_GLSL_INDENTATION_PAREN_PAIRS,
                           LANG_GLSL_LINE_COMMENT,
                           LANG_GLSL_BLOCK_COMMENT_START, LANG_GLSL_BLOCK_COMMENT_END, LANG_GLSL_BLOCK_COMMENTS_CAN_NEST,
                           LANG_GLSL_CHAR, LANG_GLSL_SINGLE_LINE_STRING, LANG_GLSL_MULTI_LINE_STRING);
        }
        case .RUST; {
            _update_blocks(document, LANG_RUST_INDENTATION_PAREN_PAIRS,
                           LANG_RUST_LINE_COMMENT,
                           LANG_RUST_BLOCK_COMMENT_START, LANG_RUST_BLOCK_COMMENT_END, LANG_RUST_BLOCK_COMMENTS_CAN_NEST,
                           LANG_RUST_CHAR, LANG_RUST_SINGLE_LINE_STRING, LANG_RUST_MULTI_LINE_STRING);
        }
    }
}

find_block_for_location :: (document: Document, loc: Text_Location, x0_inclusive := true, x1_inclusive := true, y0_inclusive := true, y1_inclusive := true) -> *Block {
    ProfileZone("find_block_for_location");

    blocks := document.blocks;
    if !blocks.count {
        return null;
    }

    block := *blocks[0];

    while block.first_child_index != -1 {
        sibling_index := block.first_child_index;

        while sibling_index != -1 {
            sibling := *blocks[sibling_index];
            if contains(sibling, loc, x0_inclusive, x1_inclusive, y0_inclusive, y1_inclusive) {
                // We found a sibling that contains our location. Set it as the current block, so that we nest to it.
                block = sibling;
                break;
            }

            sibling_index = sibling.next_sibling_index;
        }

        if sibling_index == -1 {
            // We did not find any sibling that contains our location. End.
            break;
        }
    }

    return block;
}

find_indentation_level_for_line :: (document: Document, y: s64) -> s64 {
    get_level :: inline (block: Block) -> s64 {
        // Apply indentation level from our per-parsed tree. A block can be both PREFIXED_OPEN and HANGING,
        // in which case HANGING indentation wins.
        level := block.indentation_level;
        if block.indentation_flags & .HANGING {
            level = block.indentation_level_hanging;
        } else if block.indentation_flags & .PREFIXED_OPEN {
            level = block.indentation_level_prefixed;
        }
        sanity_assert(level >= 0);

        return level;
    }

    // The Y range check is start-exclusive by design: the opening paren belongs to its parent block.
    block := find_block_for_location(document, { 0, y }, y0_inclusive = false);
    if !block {
        return 0;
    }

    level := get_level(block);

    // If this is the line of the block's closing paren and the block is not PREFIXED_CLOSE, indent it according
    // to the parent block of the topmost block that shares a line with it.
    //
    // Basically, we want to take indentation from the parent of the rightmost closing paren or the leftmost opening paren.
    // Traverse up as long as the parent block shares opening or closing line with us.
    if block.parent_index >= 0 && block.loc1.y == y && !(block.indentation_flags & .PREFIXED_CLOSE) {
        y0 := block.loc0.y;
        y1 := block.loc1.y;
        while block.parent_index >= 0 && (block.loc0.y == y0 || block.loc1.y == y1) {
            block = *document.blocks[block.parent_index];
        }

        level = get_level(block);
    }

    return level;
}

#scope_file

contains :: (block: Block, loc: Text_Location, x0_inclusive: bool, x1_inclusive: bool, y0_inclusive: bool, y1_inclusive: bool) -> bool {
    top    := ifx y0_inclusive then loc.y >= block.loc0.y else loc.y > block.loc0.y;
    bottom := ifx y1_inclusive then loc.y <= block.loc1.y else loc.y < block.loc1.y;
    left   := ifx x0_inclusive then loc.x >= block.loc0.x else loc.x > block.loc0.x;
    right  := ifx x1_inclusive then loc.x <= block.loc1.x else loc.x < block.loc1.x;

    if top && bottom {
        if block.loc0.y == block.loc1.y {
            return left && right;
        } else if block.loc0.y == loc.y {
            return left;
        } else if block.loc1.y == loc.y {
            return right;
        } else {
            return true;
        }
    }

    return false;
}

// This autobake monstrosity is my piggy attempt to make block parsing faster.
// It is exactly the same code as before, but bakes everything it can.
//
// In the best case, this allows you to skip entire blocks of code. In the worst case, it still moves
// some branches to compile-time, putting less stress on the the optimizer, branch predictor, etc.
//
// The downside is that this code will make a polymorph instantiation for every configuration.
// The speed increase is measurable. Just moving the conditions to compile time causes 2.5x speed boost.
//   -jt, 21 September 2026
_update_blocks :: (document: *Document, indentation_pairs: [] Paren_Pair,
                   $line_comment: string,
                   $block_comment_start: string, $block_comment_end: string, $block_comments_can_nest: bool,
                   $char: string, $single_line_string: string, $multi_line_string: string)
#modify {
    // The code below assumes the 3 string types have different opening/closing tokens, but in e.g. Rust this is not the case.
    // Because we don't care about other properties of the string, only whether it disables looking for parentheses,
    // we turn off duplicates here. Alternatively, we could handle this in the runtime code, but that turned out 0.5ms
    // slower on kb_text_shape.h.
    //   -jt, 12 November 2026

    if char.count {
        if char == single_line_string  single_line_string = "";
        if char == multi_line_string   multi_line_string = "";
    }

    if single_line_string.count {
        // We know char != singleline here.
        if single_line_string == multi_line_string  multi_line_string = "";
    }

    // We know multiline != char and multiline != singleline here.

    return true;
}
{
    parent_index  := 0;
    sibling_index := -1;
    {
        block := array_add(*document.blocks);
        block.loc0 = text_buffer_get_start(document.buffer);
        block.loc1 = text_buffer_get_end(document.buffer);
        block.indentation_level = 0;
    }

    inside_block_comment      := 0;
    inside_char               := false;
    inside_single_line_string := false;
    inside_multi_line_string  := false;

    for :text_buffer_temp_lines line_text, line_index: document.buffer {
        char_index := 0;

        for byte_index: 0..line_text.count - 1 {
            defer {
                char_index += cast(s64, is_utf8_char_boundary(line_text[byte_index]));
            }

            if !inside_char && !inside_single_line_string && !inside_multi_line_string {
                #if line_comment.count {
                    if inside_block_comment == 0 {
                        if String.begins_with(slice(line_text, byte_index), line_comment) {
                            break; // Skip this line entirely
                        }
                    }
                }

                #if block_comment_start.count && block_comment_end.count {
                    #if block_comments_can_nest {
                        if String.begins_with(slice(line_text, byte_index), block_comment_start) {
                            inside_block_comment += 1;

                            byte_index += block_comment_start.count - 1; // Advance over the block comment start
                            continue;
                        }
                    } else {
                        if inside_block_comment == 0 {
                            if String.begins_with(slice(line_text, byte_index), block_comment_start) {
                                inside_block_comment = 1;

                                byte_index += block_comment_start.count - 1; // Advance over the block comment start
                                continue;
                            }
                        }
                    }

                    if String.begins_with(slice(line_text, byte_index), block_comment_end) {
                        #if block_comments_can_nest {
                            inside_block_comment -= 1;
                            inside_block_comment = max(inside_block_comment, 0);
                        } else {
                            inside_block_comment = 0;
                        }

                        byte_index += block_comment_end.count - 1; // Advance over the block comment end
                        continue;
                    }
                }
            }

            #if block_comment_start.count && block_comment_end.count {
                if inside_block_comment > 0 {
                    continue;
                }
            }

            #if char.count {
                if !inside_single_line_string && !inside_multi_line_string {
                    if String.begins_with(slice(line_text, byte_index), char) {
                        if inside_char {
                            prev_is_backslash     := byte_index >= 1 && line_text[byte_index - 1] == "\\";
                            prevprev_is_backslash := byte_index >= 2 && line_text[byte_index - 2] == "\\";

                            if !prev_is_backslash || prevprev_is_backslash {
                                inside_char = false;
                            }
                        } else {
                            inside_char = true;
                        }
                    }
                }
            }

            #if single_line_string.count {
                if !inside_char && !inside_multi_line_string {
                    if String.begins_with(slice(line_text, byte_index), single_line_string) {
                        if inside_single_line_string {
                            prev_is_backslash     := byte_index >= 1 && line_text[byte_index - 1] == "\\";
                            prevprev_is_backslash := byte_index >= 2 && line_text[byte_index - 2] == "\\";

                            if !prev_is_backslash || prevprev_is_backslash {
                                inside_single_line_string = false;
                            }
                        } else {
                            inside_single_line_string = true;
                        }
                    }
                }
            }

            #if multi_line_string.count {
                if !inside_char && !inside_single_line_string {
                    if String.begins_with(slice(line_text, byte_index), multi_line_string) {
                        if inside_multi_line_string {
                            prev_is_backslash     := byte_index >= 1 && line_text[byte_index - 1] == "\\";
                            prevprev_is_backslash := byte_index >= 2 && line_text[byte_index - 2] == "\\";

                            if !prev_is_backslash || prevprev_is_backslash {
                                inside_multi_line_string = false;
                            }
                        } else {
                            inside_multi_line_string = true;
                        }
                    }
                }
            }

            if inside_char || inside_single_line_string || inside_multi_line_string {
                continue;
            }

            byte := line_text[byte_index];
            for paren_pair: indentation_pairs {
                if byte == paren_pair.open {
                    index := document.blocks.count;
                    parent := *document.blocks[parent_index];

                    block: Block;
                    block.loc0.x = char_index;
                    block.loc0.y = line_index;

                    // loc1 is properly set when we find the closing paren, but until then we set it
                    // to the end of the document, so that it forms a non-empty interval that can be
                    // found when someone searches the tree.
                    block.loc1 = text_buffer_get_end(document.buffer);

                    block.open_paren_char = byte;
                    // close_paren is set when we find the closing paren

                    //
                    // indentation_level is set based on kind of indentation block this is. We
                    // detect that here by looking for nonwhitespace character before and after the
                    // opening paren.
                    //

                    block.indentation_level = block.loc0.x + INDENTATION_STEP;

                    for 0..byte_index - 1 {
                        // TODO(jt): @Speed We could SIMD this.
                        if !String.is_any(line_text[it], String.DEFAULT_SPACES) {
                            block.indentation_flags |= .PREFIXED_OPEN;
                            block.indentation_level_prefixed = it + INDENTATION_STEP;
                            break;
                        }
                    }

                    hanging_inside_block_comment := 0;
                    hanging_byte_index           := S64_MAX;
                    for byte_index + 1..line_text.count - 1 {
                        // The comment-skipping code here handles the following cases:
                        // 
                        // if wparam { // asdf
                        //     asdf (should not hang)
                        // }
                        //
                        // if asdf { /*asdf*/
                        //     asdf (should not hang)
                        // }
                        //
                        // if asdf { /*asdf*/ asdf
                        //           asdf (should hang)
                        // }
                        
                        #if block_comment_start.count && block_comment_end.count {
                            #if line_comment.count {
                                if hanging_inside_block_comment == 0 {
                                    if String.begins_with(slice(line_text, it), line_comment) {
                                        break; // Skip hanging detection on this line
                                    }
                                }
                            }

                            #if block_comments_can_nest {
                                if String.begins_with(slice(line_text, it), block_comment_start) {
                                    hanging_inside_block_comment += 1;
                                    hanging_byte_index = min(hanging_byte_index, it);

                                    it += block_comment_start.count - 1; // Advance over block comment start
                                    continue;
                                }
                            } else {
                                if hanging_inside_block_comment == 0 {
                                    if String.begins_with(slice(line_text, it), block_comment_start) {
                                        hanging_inside_block_comment = 1;
                                        hanging_byte_index = min(hanging_byte_index, it);
                                        
                                        it += block_comment_start.count - 1; // Advance over block comment start
                                        continue;
                                    }
                                }
                            }

                            if String.begins_with(slice(line_text, it), block_comment_end) {
                                #if block_comments_can_nest {
                                    hanging_inside_block_comment -= 1;
                                    hanging_inside_block_comment = max(inside_block_comment, 0);
                                } else {
                                    hanging_inside_block_comment = 0;
                                }
                                hanging_byte_index = min(hanging_byte_index, it);

                                it += block_comment_end.count - 1; // Advance over block comment end
                                continue;
                            }

                            if hanging_inside_block_comment {
                                continue;
                            }
                        }

                        if !String.is_any(line_text[it], String.DEFAULT_SPACES) {
                            // HANGING blocks are indented Casey-style
                            block.indentation_flags |= .HANGING;
                            block.indentation_level_hanging = block.loc0.x + min(it, hanging_byte_index) - byte_index;
                            break;
                        }
                    }

                    block.parent_index = parent_index;
                    if sibling_index == -1 {
                        assert(parent.first_child_index == -1);
                        parent.first_child_index = index;
                    } else {
                        sibling := *document.blocks[sibling_index];
                        sibling.next_sibling_index = index;
                    }

                    array_add(*document.blocks, block); // We potentially invalidate pointers here, careful!

                    parent_index = index;
                    sibling_index = -1;

                    break;
                } else if byte == paren_pair.close {
                    block_index := parent_index;
                    block := *document.blocks[block_index];
                    if paren_pair.open == block.open_paren_char {
                        block.loc1.x = char_index;
                        block.loc1.y = line_index;

                        block.close_paren_char = byte;

                        for 0..byte_index - 1 {
                            // TODO(jt): @Speed We could SIMD this.
                            if !String.is_any(line_text[it], String.DEFAULT_SPACES) {
                                block.indentation_flags |= .PREFIXED_CLOSE;
                                break;
                            }
                        }

                        parent_index  = block.parent_index;
                        sibling_index = block_index;
                    }

                    // Ignoring mismatching closing parens is an alright behavior, but maybe there
                    // is something better we can do?

                    break;
                }
            }
        }
    }
}