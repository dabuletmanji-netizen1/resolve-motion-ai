# Resolve Studio MCP

A local MCP server for Claude Desktop and Gemini CLI. Ask your model to make
Resolve-ready assets: timed SRT subtitles, animated Fusion Text+ title
compositions, and optional Gemini-generated WAV narration.

## Requirements

- Windows PowerShell 5.1 or later
- DaVinci Resolve for importing the generated assets
- A Gemini API key only for voiceover generation

No PowerShell modules or package installation are required. The MCP server
writes generated files to `%USERPROFILE%\Videos\ResolveStudio` by default.
It does not overwrite existing output files.

## Gemini voiceovers

Set `GEMINI_API_KEY` in the environment used to launch your MCP client. The
server uses Google's Gemini text-to-speech API. Claude or Gemini can still
prepare scripts and captions without this key; only `generate_voiceover`
requires it.

For the current PowerShell window:

```powershell
$env:GEMINI_API_KEY = "your-key"
```

For a persistent Windows user environment, set the variable in Windows
Environment Variables, then restart Claude Desktop or the Gemini CLI.

## Connect Gemini CLI

Add a server entry to `%USERPROFILE%\.gemini\settings.json` (merge it into the
existing `mcpServers` object; do not replace unrelated settings):

```json
{
  "mcpServers": {
    "resolve-studio": {
      "command": "powershell",
      "args": [
        "-NoLogo",
        "-NoProfile",
        "-ExecutionPolicy",
        "Bypass",
        "-File",
        "C:\\Users\\YOUR_NAME\\Downloads\\New folder (2)\\resolve_studio_mcp.ps1"
      ]
    }
  }
}
```

Replace `YOUR_NAME` with your Windows account folder. Restart Gemini CLI. Ask
it to list its available MCP tools; `get_resolve_status`, `create_srt`,
`create_fusion_title`, and `generate_voiceover` should appear.

## Connect Claude Desktop

Add the same server under `mcpServers` in
`%APPDATA%\Claude\claude_desktop_config.json`, using the actual absolute path
to the script:

```json
{
  "mcpServers": {
    "resolve-studio": {
      "command": "powershell",
      "args": [
        "-NoLogo",
        "-NoProfile",
        "-ExecutionPolicy",
        "Bypass",
        "-File",
        "C:\\Users\\YOUR_NAME\\Downloads\\New folder (2)\\resolve_studio_mcp.ps1"
      ]
    }
  }
}
```

Restart Claude Desktop after saving the configuration.

## Run the local browser app

The browser UI talks to a local-only web service, which invokes the same MCP
tools used by Claude Desktop and Gemini CLI. The web service binds to
`127.0.0.1`; it is not exposed to the internet.

1. Enable Resolve scripting as described below, and open a Resolve project.
2. If you want voiceovers, set `GEMINI_API_KEY` in the environment first.
3. Open PowerShell in this folder and run:

   ```powershell
   .\start_app.ps1
   ```

4. The app opens at `http://127.0.0.1:8765/`. Keep the PowerShell window open
   while using it; press Ctrl+C in that window to stop the server.

Use the sidebar to create SRT captions, preview and save an animated Fusion
title, generate a WAV voiceover, check Resolve status, create a timeline from
local video/image paths, import files into the Media Pool, or attach a Fusion
title to a timeline clip. Filenames are saved under
`%USERPROFILE%\Videos\ResolveStudio` unless a tool is given another folder.

## GitHub Pages preview

The workflow in `.github/workflows/pages.yml` publishes **only `index.html`**
as a static preview. It does not publish the local bridge or give the hosted
page access to Resolve. To enable it, push the project to the `main` branch and
select **Settings > Pages > Build and deployment > GitHub Actions**. The
preview is published when the workflow runs.

GitHub Pages sites are normally public even when their source repository is
private, and private-repository Pages availability depends on your GitHub plan.
Do not enable Pages unless you are comfortable with the hosted preview being
publicly reachable. Use `start_app.ps1` on the Resolve PC for the working,
connected app.

## Use it

Submit your creative brief in Claude or Gemini CLI chat. The model can call the
MCP tools and report the resulting file paths. For example:

> Create a 30-second upbeat product video. Draft concise narration and timed
> captions, save the SRT, create an animated Fusion title with the title
> “Meet Nova” and subtitle “Built for your next idea”, and generate a warm
> voiceover.

The model should use `create_srt` with captions in chronological order and
start/end times measured in seconds. Use `create_fusion_title` for an animated
five-second title composition. Use `generate_voiceover` for narration; it
accepts up to 8,000 characters per request. Review generated narration,
captions, and timing before publishing.

## Import into DaVinci Resolve

- **SRT:** import the `.srt` file into the Media Pool, or use Resolve's subtitle
  import workflow.
- **Fusion title:** in Resolve, choose **File > Import > Fusion Composition**
  and select the `.setting` file, then place the imported composition on a
  timeline. Or use `resolve_attach_fusion_title` to attach it to a clip on the
  first video track of the current timeline.
- **Voiceover:** import the `.wav` file into the Media Pool and place it on an
  audio track. `resolve_import_media` can import it into the open project's
  Media Pool for you.

## Enable local Resolve scripting

For project and timeline tools, open DaVinci Resolve and go to **Preferences >
System > General > External scripting using**, choose **Local**, save the
setting, and restart Resolve. Then restart your MCP client and ask it to call
`get_resolve_status`. `resolve_create_timeline` creates a new named timeline
from ordered video or image files in the open project. It refuses to overwrite
an existing timeline with the same name and saves the project after creation.
`resolve_attach_fusion_title` attaches the generated title to the chosen clip
on video track 1 and saves the project. The server does not render or publish
the finished video automatically.
