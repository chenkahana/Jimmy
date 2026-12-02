#!/usr/bin/env python3
"""Writes the unsigned "Move Podcasts to Jimmy" shortcut.

Get Podcasts from Library -> Combine Text (new lines) -> URL Encode -> Open
jimmy://import?text=<lines>. The first two steps are the ones Shortcuts' own "Get Podcasts from
Library" shortcut uses, which works on an iPhone (iOS 27): a Podcast combined as text is
"Name by Author (https://podcasts.apple.com/...id...)", or just the name for a show with no Apple
Podcasts page. Its "Feed URL" property comes out empty there, so no property is read. Jimmy reads
the lines with LinkTextParser.parse(_:oneShowPerLine:). Sign the output with
`shortcuts sign --mode anyone` (Tools/shortcut/build.sh) before shipping it.
"""
import plistlib
import sys
import uuid


def new_uuid():
    return str(uuid.uuid4()).upper()


def output(output_uuid, name):
    return {"OutputUUID": output_uuid, "Type": "ActionOutput", "OutputName": name}


def ref(output_uuid, name):
    return {"Value": output(output_uuid, name), "WFSerializationType": "WFTextTokenAttachment"}


def action(identifier, uid, **parameters):
    return {"WFWorkflowActionIdentifier": identifier,
            "WFWorkflowActionParameters": {"UUID": uid, **parameters}}


podcasts, combined, encoded = (new_uuid() for _ in range(3))
prefix = "jimmy://import?text="

shortcut = {
    "WFWorkflowClientVersion": "2607.0.2",
    "WFWorkflowMinimumClientVersion": 900,
    "WFWorkflowMinimumClientVersionString": "900",
    "WFWorkflowIcon": {"WFWorkflowIconStartColor": 463140863, "WFWorkflowIconGlyphNumber": 61440},
    "WFWorkflowImportQuestions": [],
    "WFWorkflowInputContentItemClasses": [],
    "WFWorkflowTypes": [],
    "WFWorkflowHasShortcutInputVariables": False,
    "WFWorkflowActions": [
        action("is.workflow.actions.getpodcastsfromlibrary", podcasts),
        action("is.workflow.actions.text.combine", combined,
               text=ref(podcasts, "Podcasts"), WFTextSeparator="New Lines"),
        action("is.workflow.actions.urlencode", encoded,
               WFInput=ref(combined, "Combined Text"), WFEncodeMode="Encode"),
        action("is.workflow.actions.openurl", new_uuid(),
               WFInput={"Value": {"string": prefix + "\ufffc",
                                  "attachmentsByRange": {f"{{{len(prefix)}, 1}}": output(encoded, "URL Encoded Text")}},
                        "WFSerializationType": "WFTextTokenString"}),
    ],
}

with open(sys.argv[1], "wb") as out:
    plistlib.dump(shortcut, out, fmt=plistlib.FMT_BINARY)
