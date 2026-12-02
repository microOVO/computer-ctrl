import { McpServer } from '@modelcontextprotocol/sdk/server/mcp.js';
import { StdioServerTransport } from '@modelcontextprotocol/sdk/server/stdio.js';
import { callDesktop, closeDesktop, desktopInfo, tools } from './lib/desktop.js';

const server = new McpServer({ name: 'computer-ctrl', version: '1.2.0' }, {
  instructions: 'Local computer use. Session capabilities: ' + JSON.stringify(desktopInfo()),
});

function text(value) {
  return { type: 'text', text: typeof value === 'string' ? value : JSON.stringify(value) };
}

for (const [name, tool] of Object.entries(tools)) {
  server.registerTool(name, {
    description: tool.description,
    inputSchema: tool.schema,
    annotations: { openWorldHint: false, ...tool.annotations },
  }, async (args, context) => {
    try {
      const result = await callDesktop(name, args, context.signal);
      if (name === 'observe_window') {
        const { screenshot, ...details } = result;
        const content = [text(details)];
        if (screenshot) content.push({ type: 'image', mimeType: 'image/png', data: screenshot });
        return { content };
      }
      return { content: [text(result)] };
    } catch (error) {
      return { isError: true, content: [text(error.message)] };
    }
  });
}

const transport = new StdioServerTransport();
await server.connect(transport);
server.server.onclose = closeDesktop;
process.stdin.once('end', () => { void server.close(); });
