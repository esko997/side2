side2.mcp.register_tool({
    name="list_buffers", description="List the open SIDE2 buffers and their revisions.",
    inputSchema={type="object",properties={}}
},function() return {buffers=side2.buffers()} end)
side2.mcp.register_resource({
    uri="side2://workspace/buffers",name="Open buffers",mimeType="application/json"
},function() return {buffers=side2.buffers()} end)
