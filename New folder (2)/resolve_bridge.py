import json
import os
import sys


RESOLVE_ROOT = r"C:\Program Files\Blackmagic Design\DaVinci Resolve"
RESOLVE_MODULES = os.path.join(RESOLVE_ROOT, "ResolvePython", "lib", "modules")


def fail(message):
    print(json.dumps({"ok": False, "error": message}))
    return 0


def main():
    try:
        request = json.load(sys.stdin)
        sys.path.insert(0, RESOLVE_MODULES)
        import DaVinciResolveScript as resolve_script

        resolve = resolve_script.scriptapp("Resolve")
        if resolve is None:
            return fail(
                "Could not connect to DaVinci Resolve. In Resolve, open "
                "Preferences > System > General, set External scripting using "
                "to Local, save the setting, and restart Resolve."
            )

        manager = resolve.GetProjectManager()
        project = manager.GetCurrentProject() if manager else None
        if project is None:
            return fail("Resolve is connected, but no project is open.")

        action = request.get("action")
        if action == "status":
            timeline = project.GetCurrentTimeline()
            return succeed(
                {
                    "connected": True,
                    "project": project.GetName(),
                    "timeline": timeline.GetName() if timeline else None,
                    "timelineCount": project.GetTimelineCount(),
                }
            )

        if action == "import_media":
            paths = request.get("paths")
            if not isinstance(paths, list) or not paths:
                return fail("Provide at least one media file path.")
            for path in paths:
                if not os.path.isfile(path):
                    return fail("Media file does not exist: " + str(path))
            items = project.GetMediaPool().ImportMedia(paths)
            if not items:
                return fail("Resolve did not import the requested media.")
            return succeed(
                {
                    "importedCount": len(items),
                    "project": project.GetName(),
                    "files": paths,
                }
            )

        if action == "create_timeline":
            name = request.get("name")
            paths = request.get("video_files")
            if not isinstance(name, str) or not name.strip():
                return fail("Provide a non-empty timeline name.")
            if not isinstance(paths, list) or not paths:
                return fail("Provide at least one video or image file.")
            for path in paths:
                if not os.path.isfile(path):
                    return fail("Source media file does not exist: " + str(path))

            existing_names = []
            for index in range(1, project.GetTimelineCount() + 1):
                existing = project.GetTimelineByIndex(index)
                if existing:
                    existing_names.append(existing.GetName())
            if name in existing_names:
                return fail("A timeline named '" + name + "' already exists.")

            media_pool = project.GetMediaPool()
            items = media_pool.ImportMedia(paths)
            if not items or len(items) != len(paths):
                return fail("Resolve could not import all source media files.")
            timeline = media_pool.CreateTimelineFromClips(name, items)
            if timeline is None:
                return fail("Resolve could not create the timeline.")
            if not project.SetCurrentTimeline(timeline):
                return fail("The timeline was created but could not be selected.")
            if not manager.SaveProject():
                return fail("The timeline was created, but Resolve could not save the project.")
            return succeed(
                {
                    "project": project.GetName(),
                    "timeline": timeline.GetName(),
                    "sourceCount": len(items),
                }
            )

        if action == "attach_fusion_title":
            title_path = request.get("title_file")
            if not isinstance(title_path, str) or not os.path.isfile(title_path):
                return fail("Fusion title file does not exist.")
            timeline = project.GetCurrentTimeline()
            if timeline is None:
                return fail("Open a timeline before attaching a Fusion title.")
            video_track = timeline.GetItemListInTrack("video", 1) or []
            if not video_track:
                return fail("The current timeline has no clips on video track 1.")
            clip_index = request.get("clip_index", 0)
            if not isinstance(clip_index, int) or clip_index < 0 or clip_index >= len(video_track):
                return fail("clip_index is outside the available clips on video track 1.")
            if video_track[clip_index].ImportFusionComp(title_path) is None:
                return fail("Resolve could not attach the Fusion composition to that clip.")
            if not manager.SaveProject():
                return fail("The title was attached, but Resolve could not save the project.")
            return succeed(
                {
                    "project": project.GetName(),
                    "timeline": timeline.GetName(),
                    "clip": video_track[clip_index].GetName(),
                    "titleFile": title_path,
                }
            )

        return fail("Unknown Resolve bridge action: " + str(action))
    except Exception as error:
        return fail("Resolve scripting failed: " + str(error))


def succeed(result):
    result["ok"] = True
    print(json.dumps(result, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    sys.exit(main())
