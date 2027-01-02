
// The app allocates texture ids.
//
// Various renderers can have different limits on the range and sparsity of ids, e.g. they can be array indices.
// Don't assume texture ids always go through a hash table indirection: allocate densely and start close to zero.
Texture_ID :: #type,isa u32;

//
// The render commands are maximally flexible, allowing you to change anything from command to command.
// Maybe this isn't such a good idea, because the flexibility isn't really utilized much in practice.
// The renderers then have to deal with this flexibility, trying to batch stuff and minimize transitions.
//
// Paradoxically, both the classic immediate style renderers and the modern bindless renderers don't mind
// this very much from the user perspective: immediate renderers likely try to batch stuff internally
// and bindless might suffer inefficiencies because of this. It is the "modern" 2010-2020 style renderers where
// this is the most painful.
//
// Maybe we should rethink this API to optimize for pre-bindless modern APIs, especially since OpenGL is
// slowly dying and the shiny bindless future isn't here yet?
//
//     -jt, 1 January 2027
//


Render_Command :: struct {
    type: Render_Command_Type;
    rect: Rect;
    texture_rect: Rect;              // Unused for SET_SCISSOR, DRAW_COLOR_RECT
    texture_id: Texture_ID;          // Unused for SET_SCISSOR, DRAW_COLOR_RECT
    color := Vector4.{ 0, 0, 0, 1 }; // Unused for SET_SCISSOR
}

Render_Command_Type :: enum u32 {
    DRAW_COLOR_RECT    :: 0;
    DRAW_TEXT          :: 1;
    DRAW_TEXT_SUBPIXEL :: 2;
    SET_SCISSOR        :: 3;
}

Texture_Filter :: enum {
    NEAREST :: 0;
    LINEAR  :: 1;
}

Renderer :: struct {
    begin_frame:  (clear_color: Vector4); // Can block
    submit_frame: ();

    //
    // Things that should be called in between begin_frame and submit_frame.
    // Some renderers (OpenGL/D3D11) may work despite, but it is probably still a good idea.
    //
    // Previously, creating and uploading textures used to work outside of begin_frame/submit_frame,
    // but having it confined simplifies the renderer design on modern APIs. Implementations like wgpu
    // do hoisting, where uploads are prepended to the next submission, but this makes it difficult to
    // combine uploads and draws:
    //
    // upload(resource_1) -> draw_with(resource_1) -> upload(resource_1) -> draw_with(resource_1)
    //                                                ^
    //                                                hoisted before the first draw
    //
    // ... so now you have to create resources on the first frame:
    //
    // if first_frame {
    //   create_textures();
    // }
    //

    create_texture_r8unorm: (texture_id: Texture_ID, data: [] u8, width: s32, height: s32, filter: Texture_Filter);
    update_texture_r8unorm: (texture_id: Texture_ID, data: [] u8, update_rect: IRect); // data is width*height*1 of the orignal texture.
    create_texture_rgba8unorm: (texture_id: Texture_ID, data: [] u8, width: s32, height: s32, filter: Texture_Filter);
    update_texture_rgba8unorm: (texture_id: Texture_ID, data: [] u8, update_rect: IRect); // data is width*height*4 of the orignal texture.
    
    draw: (render_commands: [] Render_Command); // You can call draw multiple times, if you really want.
}
