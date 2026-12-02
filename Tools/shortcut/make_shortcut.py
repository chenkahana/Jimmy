#!/usr/bin/env python3
"""Writes the unsigned "Move Podcasts to Jimmy" shortcut.

Get Podcasts from Library -> Repeat with Each: Get Details of Podcast (Store ID), Get Details of
Podcast (Name), Text "<Store ID><tab><Name>" -> Combine Text (new lines) -> URL Encode -> Open
jimmy://import?text=<lines>. Jimmy resolves the ids in one batched lookup and searches by name for
a show with no id (see LinkTextParser and LibraryImportSession). Sign the output with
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


def text(parts):
    """A text field from literal strings and variable attachments, in order."""
    string, attachments = "", {}
    for part in parts:
        if isinstance(part, str):
            string += part
        else:
            attachments[f"{{{len(string)}, 1}}"] = part
            string += "\ufffc"
    return {"Value": {"string": string, "attachmentsByRange": attachments},
            "WFSerializationType": "WFTextTokenString"}


def action(identifier, uid=None, **parameters):
    return {"WFWorkflowActionIdentifier": identifier,
            "WFWorkflowActionParameters": {**({"UUID": uid} if uid else {}), **parameters}}


podcasts, store_id, name, line, repeat_results, combined, encoded = (new_uuid() for _ in range(7))
repeat_group = new_uuid()
repeat_item = {"Value": {"Type": "Variable", "VariableName": "Repeat Item"},
               "WFSerializationType": "WFTextTokenAttachment"}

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
        action("is.workflow.actions.repeat.each", None, GroupingIdentifier=repeat_group,
               WFControlFlowMode=0, WFInput=ref(podcasts, "Podcasts")),
        action("is.workflow.actions.properties.podcastshow", store_id,
               WFInput=repeat_item, WFContentItemPropertyName="Store ID"),
        action("is.workflow.actions.properties.podcastshow", name,
               WFInput=repeat_item, WFContentItemPropertyName="Name"),
        action("is.workflow.actions.gettext", line,
               WFTextActionText=text([output(store_id, "Store ID"), "\t", output(name, "Name")])),
        action("is.workflow.actions.repeat.each", repeat_results, GroupingIdentifier=repeat_group,
               WFControlFlowMode=2),
        action("is.workflow.actions.text.combine", combined,
               text=ref(repeat_results, "Repeat Results"), WFTextSeparator="New Lines"),
        action("is.workflow.actions.urlencode", encoded,
               WFInput=ref(combined, "Combined Text"), WFEncodeMode="Encode"),
        action("is.workflow.actions.openurl", new_uuid(),
               WFInput=text(["jimmy://import?text=", output(encoded, "URL Encoded Text")])),
    ],
}

with open(sys.argv[1], "wb") as out:
    plistlib.dump(shortcut, out, fmt=plistlib.FMT_BINARY)
