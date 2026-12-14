//
// This file provides basic support for the C# Programming language.
//
// This is not yet very well tested, so expect bugs.
//
// The lexer in this file is a modified version of the C lexer from lang_c.jai.
//

LANG_CSHARP_LINE_COMMENT        :: "//";
LANG_CSHARP_BLOCK_COMMENT_START :: "/*";
LANG_CSHARP_BLOCK_COMMENT_END   :: "*/";
LANG_CSHARP_BLOCK_COMMENTS_CAN_NEST :: false;

// TODO(jt): C# has verbatim string literals @"string" and raw string literals """string""" (the number of " is arbitrary),
// both of which can be multiline. We support none of this currently. For verbatim @"string", we'd have to split the begin/end
// of multiline string. For raw strings... idk. I don't want to do it.
LANG_CSHARP_CHAR               :: "'";
LANG_CSHARP_SINGLE_LINE_STRING :: "\"";
LANG_CSHARP_MULTI_LINE_STRING  :: "";

LANG_CSHARP_SURROUND_PAREN_PAIRS :: Paren_Pair.[
    { #char "{", #char "}" },
    { #char "(", #char ")" },
    { #char "[", #char "]" },
    { #char "\"", #char "\"" },
    { #char "'", #char "'" },
];

LANG_CSHARP_INDENTATION_PAREN_PAIRS :: Paren_Pair.[
    { #char "{", #char "}" },
    { #char "(", #char ")" },
    { #char "[", #char "]" },
];

lang_csharp_update_tokens :: (document: *Document) {
    ProfileZone("lang_csharp_update_tokens");

    sanity_assert(document != null);
    if document == null {
        return;
    }

    array_reset_keeping_memory(*document.tokens);

    // TODO(jt): @Speed @Memory This always copies the entire text buffer. While this is bad,
    // it is also much faster than the actual lexing for the sizes of buffers we support lexing for.
    // When I tried lexing on noncontiguous data (a stripped down gap buffer), this brought additional
    // complications, such as branching on each index operator, and complicated reconstruction of strings
    // in lexer_eat_identifier, if those strings crossed the gap.
    //
    // UPDATE: We could do also try a chunked approach, where the input is two chunks pulled either
    // from the backing data or temp (depending on whether the chunk crosses the gap). As we consume the input,
    // we unstream the chunk behind us and stream in the one ahead.
    contents := gap_buffer_make_view(document.buffer.gb, 0, document.buffer.gb.count,, temp);

    lexer: Lexer;
    lexer.input = cast(string, contents);

    while 1 {
        token := get_next_token(*lexer);

        if lexer.reported_error          break;
        if token.type == .END_OF_INPUT   break;

        if token.type == .UNINITIALIZED  continue;
        if token.type == .INVALID        continue;
        // We currently don't have special handling for these, so don't send them down the pipe.
        if token.type == .IDENTIFIER     continue;
        if token.type == .PUNCTUATION    continue;

        if token.loc0 == token.loc1      continue; // Empty token.

        array_add(*document.tokens, token);
    }
}

#scope_file

get_next_token :: (lexer: *Lexer) -> Token {
    lexer_eat_whitespace(lexer);

    token: Token;
    lexer_set_token_start(lexer, *token);
    lexer_set_token_end(lexer, *token);

    if lexer.input.count == 0 {
        token.type = .END_OF_INPUT;
        lexer_write_recent_token(lexer, token);

        return token;
    }

    c := lexer.input[0];

    if c == "." || is_digit(c) {
        parse_number_or_period(lexer, *token);
    } else if is_alpha(c) || c == "_" {
        parse_identifier_or_keyword(lexer, *token);
    } else if c == {
        // TODO(jt): @Incomplete We are missing at least these operators: <<<, >>>, >>>=, <<<=, ??, ??=, =>.
        // Because we don't currently highlight them, it doesn't matter that much (worst case we generate invalid tokens),
        // but eventually this should be tightened up.
        
        case ":";   parse_simple(lexer, *token);
        case "?";   parse_simple(lexer, *token);

        case "=";   parse_equal(lexer, *token);
        case "-";   parse_minus(lexer, *token);
        case "+";   parse_plus(lexer, *token);
        case "*";   parse_asterisk(lexer, *token);
        case "<";   parse_less_than_or_include(lexer, *token);
        case ">";   parse_greater_than(lexer, *token);
        case "!";   parse_bang(lexer, *token);
        case "#";   parse_directive(lexer, *token);
        // TODO(jt): @Incomplete @ -> parse_verbatim_string_literal(lexer, *token);
        // TODO(jt): @Incomplete $ -> parse_interpolated_string_literal(lexer, *token);
        case "\"";  parse_string_literal(lexer, *token);
        case "'";   parse_char_literal(lexer, *token);
        case "/";   parse_slash_or_comment(lexer, *token);
        case "&";   parse_ampersand(lexer, *token);
        case "|";   parse_pipe(lexer, *token);
        case "%";   parse_percent(lexer, *token);
        case "^";   parse_caret(lexer, *token);

        case ";";   parse_simple(lexer, *token);
        case "\\";  parse_simple(lexer, *token);
        case ",";   parse_simple(lexer, *token);
        case "{";   parse_simple(lexer, *token);
        case "}";   parse_simple(lexer, *token);
        case "(";   parse_simple(lexer, *token);
        case ")";   parse_simple(lexer, *token);
        case "[";   parse_simple(lexer, *token);
        case "]";   parse_simple(lexer, *token);

        case "~";   parse_simple(lexer, *token);
        case "`";   parse_simple(lexer, *token);

        case; {
            token.type = .INVALID;
            lexer_advance_horizontally(lexer);
        }
    }

    lexer_write_recent_token(lexer, token);

    return token;
}

parse_simple :: (lexer: *Lexer, token: *Token) {
    token.type = .PUNCTUATION;
    lexer_advance_horizontally(lexer);
    lexer_set_token_end(lexer, token);
}


parse_number_or_period :: (lexer: *Lexer, token: *Token) {
    /*
    f suffix -> float   (default is double)
    m suffix -> decimal (default is double)
    floats, doubles and decimals support scientific notation: 1.5e6

    0x -> hex int
    0b -> binary int
    L suffix -> long
    U suffix -> uint
    UL suffix -> ulong
    underscore separators can be anywhere
    */
    start_c := lexer.input[0];
    parsed_decimal_point := start_c == ".";

    token.type = .NUMBER_LITERAL;
    lexer_advance_horizontally(lexer);

    if lexer.input.count {
        must_be_float_or_decimal := false;
        
        if parsed_decimal_point && !is_digit(lexer.input[0]) {
            // Not a number literal after all.
            token.type = .PUNCTUATION;
        } else if start_c == "0" && lexer_byte_is_any(lexer, "xX") {
            // Hexadecimal
            lexer_advance_horizontally(lexer);
            while lexer.input.count && lexer_byte_is_any(lexer, "0123456789aAbBcCdDeEfF_") {
                lexer_advance_horizontally(lexer);
            }
        } else if start_c == "0" && lexer_byte_is_any(lexer, "bB") {
            // Binary
            lexer_advance_horizontally(lexer);
            while lexer.input.count && lexer_byte_is_any(lexer, "01_") {
                lexer_advance_horizontally(lexer);
            }
        } else {
            // Any numeric literal
            while lexer.input.count && lexer_byte_is_any(lexer, "0123456789_.") {
                if lexer_byte_equals(lexer, ".") {
                    if parsed_decimal_point {
                        break;
                    }
                    parsed_decimal_point = true;
                }

                lexer_advance_horizontally(lexer);
            }
            
            must_be_float_or_decimal = parsed_decimal_point;

            // Parse exponent
            if lexer_byte_is_any(lexer, "eE") {
                lexer_advance_horizontally(lexer);

                if lexer.input.count && lexer_byte_is_any(lexer, "+-") {
                    lexer_advance_horizontally(lexer);
                }

                while lexer.input.count && lexer_byte_matches(lexer, is_digit) {
                    lexer_advance_horizontally(lexer);
                }
                
                must_be_float_or_decimal = true;
            }
        }
        
        // Parse suffixes
        if must_be_float_or_decimal {
            if lexer_byte_is_any(lexer, "fFmM") {
                lexer_advance_horizontally(lexer);
            }
        } else {
            if lexer_byte_is_any(lexer, "uU") {
                lexer_advance_horizontally(lexer);
                if lexer_byte_is_any(lexer, "lL") {
                    lexer_advance_horizontally(lexer);
                }
            } else if lexer_byte_is_any(lexer, "lL") {
                lexer_advance_horizontally(lexer);
            } else if lexer_byte_is_any(lexer, "fFmM") {
                lexer_advance_horizontally(lexer);
            }
        }
    }
    
    lexer_set_token_end(lexer, token);
}

parse_identifier_or_keyword :: (lexer: *Lexer, token: *Token) {
    ident := lexer_eat_identifier(lexer);

    token.type = .IDENTIFIER;
    if lexer_is_keyword(ident, KEYWORDS) {
        token.type = .KEYWORD;
    }

    lexer_set_token_end(lexer, token);
}

parse_equal :: (lexer: *Lexer, token: *Token) {
    token.type = .PUNCTUATION;
    lexer_advance_horizontally(lexer);

    if lexer.input.count {
        c := lexer.input[0];
        if c == {
            case "=";  lexer_advance_horizontally(lexer);
        }
    }

    lexer_set_token_end(lexer, token);
}

parse_minus :: (lexer: *Lexer, token: *Token) {
    token.type = .PUNCTUATION;
    lexer_advance_horizontally(lexer);

    if lexer.input.count {
        c := lexer.input[0];
        if c == {
            case "=";  #through;
            case ">";  #through;
            case "-";  lexer_advance_horizontally(lexer);
        }
    }

    lexer_set_token_end(lexer, token);
}

parse_plus :: (lexer: *Lexer, token: *Token) {
    token.type = .PUNCTUATION;
    lexer_advance_horizontally(lexer);

    if lexer.input.count {
        c := lexer.input[0];
        if c == {
            case "=";  #through;
            case "+";  lexer_advance_horizontally(lexer);
        }
    }

    lexer_set_token_end(lexer, token);
}

parse_asterisk :: (lexer: *Lexer, token: *Token) {
    token.type = .PUNCTUATION;
    lexer_advance_horizontally(lexer);

    if lexer.input.count {
        c := lexer.input[0];
        if c == {
            case "=";  lexer_advance_horizontally(lexer);
        }
    }

    lexer_set_token_end(lexer, token);
}

parse_less_than_or_include :: (lexer: *Lexer, token: *Token) {
    token.type = .PUNCTUATION;
    lexer_advance_horizontally(lexer);

    if lexer.input.count {
        recent := lexer_read_recent_token(lexer);
        c := lexer.input[0];
        if c == {
            case "=";  #through;
            case "<";  lexer_advance_horizontally(lexer);
        }
    }
    
    lexer_set_token_end(lexer, token);
}

parse_greater_than :: (lexer: *Lexer, token: *Token) {
    token.type = .PUNCTUATION;
    lexer_advance_horizontally(lexer);

    if lexer.input.count {
        c := lexer.input[0];
        if c == {
            case "=";  #through;
            case ">";  lexer_advance_horizontally(lexer);
        }
    }

    lexer_set_token_end(lexer, token);
}

parse_bang :: (lexer: *Lexer, token: *Token) {
    token.type = .PUNCTUATION;
    lexer_advance_horizontally(lexer);

    if lexer.input.count {
        c := lexer.input[0];
        if c == {
            case "=";  lexer_advance_horizontally(lexer);
        }
    }

    lexer_set_token_end(lexer, token);
}

parse_directive :: (lexer: *Lexer, token: *Token) {
    lexer_advance_horizontally(lexer);
    lexer_eat_whitespace(lexer);

    ident := lexer_eat_identifier(lexer);
    if ident.count  {
        token.type = .DIRECTIVE;
    }

    lexer_set_token_end(lexer, token);
}

parse_string_literal :: (lexer: *Lexer, token: *Token) {
    token.type = .STRING_LITERAL;
    lexer_advance_horizontally(lexer);

    escape := false;
    while lexer.input.count {
        c := lexer.input[0];
        if c == "\n" {
            lexer_advance(lexer);
            break;
        }

        if c == "\"" && !escape {
            lexer_advance_horizontally(lexer);
            break;
        }

        escape = !escape && c == "\\";

        lexer_advance_horizontally(lexer);
    }

    lexer_set_token_end(lexer, token);
}

parse_char_literal :: (lexer: *Lexer, token: *Token) {
    Advance :: () #expand {
        lexer_advance(lexer);
        if lexer.input.count == 0 {
            return,invoker;
        }
        c = lexer.input[0];
    }

    AdvanceHorizontally :: () #expand {
        lexer_advance_horizontally(lexer);
        if lexer.input.count == 0 {
            return,invoker;
        }
        c = lexer.input[0];
    }

    token.type = .CHAR_LITERAL;

    escape := false;
    c: u8;

    AdvanceHorizontally(); // Consume starting '

    if c == "\\" {
        escape = true;
        AdvanceHorizontally(); // Consume escape
    }

    if c == "'" && !escape {
        token.type = .INVALID;
        AdvanceHorizontally(); // Consume invalid ending '
        lexer_set_token_end(lexer, token);

        return;
    }

    Advance(); // Consume the character itself. This can be a newline in invalid inputs.

    if c == "'" {
        AdvanceHorizontally(); // The ending '
    } else {
        token.type = .INVALID;
    }
    lexer_set_token_end(lexer, token);
}

parse_slash_or_comment :: (lexer: *Lexer, token: *Token) {
    token.type = .PUNCTUATION;
    lexer_advance_horizontally(lexer);

    if lexer.input.count {
        c := lexer.input[0];
        if c == {
            case "="; {
                lexer_advance_horizontally(lexer);
            }
            case "/"; {
                token.type = .LINE_COMMENT;
                lexer_eat_until_newline(lexer);
            }
            case "*"; {
                token.type = .BLOCK_COMMENT;
                lexer_advance_horizontally(lexer);

                while lexer.input.count {
                    c0 := lexer.input[0];
                    if c0 == "*" {
                        if lexer.input.count > 1 {
                            c1 := lexer.input[1];
                            if c1 == "/" {
                                lexer_advance_horizontally(lexer);
                                lexer_advance_horizontally(lexer);
                                break;
                            }
                        }
                    }

                    lexer_advance(lexer);
                }
            }
        }
    }

    lexer_set_token_end(lexer, token);
}

parse_ampersand :: (lexer: *Lexer, token: *Token) {
    token.type = .PUNCTUATION;
    lexer_advance_horizontally(lexer);

    if lexer.input.count {
        c := lexer.input[0];
        if c == {
            case "=";  #through;
            case "&";  lexer_advance_horizontally(lexer);
        }
    }

    lexer_set_token_end(lexer, token);
}

parse_pipe :: (lexer: *Lexer, token: *Token) {
    token.type = .PUNCTUATION;
    lexer_advance_horizontally(lexer);

    if lexer.input.count {
        c := lexer.input[0];
        if c == {
            case "=";  #through;
            case "|";  lexer_advance_horizontally(lexer);
        }
    }

    lexer_set_token_end(lexer, token);
}

parse_percent :: (lexer: *Lexer, token: *Token) {
    token.type = .PUNCTUATION;
    lexer_advance_horizontally(lexer);

    if lexer.input.count {
        c := lexer.input[0];
        if c == {
            case "=";  lexer_advance_horizontally(lexer);
        }
    }

    lexer_set_token_end(lexer, token);
}

parse_caret :: (lexer: *Lexer, token: *Token) {
    token.type = .PUNCTUATION;
    lexer_advance_horizontally(lexer);

    if lexer.input.count {
        c := lexer.input[0];
        if c == {
            case "=";  lexer_advance_horizontally(lexer);
        }
    }

    lexer_set_token_end(lexer, token);
}

KEYWORDS :: string.[
    // Regular keywords.
    // https://learn.microsoft.com/en-us/dotnet/csharp/language-reference/keywords/
    
    "abstract", "as",
    "base", "bool", "break", "byte",
    "case", "catch", "char", "checked", "class", "const", "continue",
    "decimal", "default", "delegate", "do", "double",
    "else", "enum", "event", "explicit", "extern",
    "false", "finally", "fixed", "float", "for", "foreach",
    "goto",
    "if", "implicit", "in", "int", "interface", "internal", "is",
    "lock", "long",
    "namespace", "new", "null",
    "object", "operator", "out", "override",
    "params", "private", "protected", "public",
    "readonly", "ref", "return",
    "sbyte", "sealed", "short", "sizeof", "stackalloc", "static", "string",
    "struct", "switch",
    "this", "throw", "true", "try", "typeof",
    "uint", "ulong", "unchecked", "unsafe", "ushort", "using",
    "virtual", "void", "volatile",
    "while",
    
    // There's also contextual keywords. They most are not here yet, as they seemed... contextual.
    
    "nint", "nuint",
];
