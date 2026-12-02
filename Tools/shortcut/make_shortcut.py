#!/usr/bin/env python3
"""Writes the unsigned "Move Podcasts to Jimmy" shortcut.

Get Podcasts from Library -> Repeat with Each: Text "<Feed URL><tab><Name>" -> Combine Text (new
lines) -> URL Encode -> Open jimmy://import?text=<lines>. Jimmy subscribes to each feed and searches
by name for a show whose feed is empty (see LinkTextParser and LibraryImportSession). The show's
properties are read the way Shortcuts' own editor writes them: property aggrandizements on the Repeat
Item ("Feed URL"; "Name" with WFItemName), as in shortcuts exported from Shortcuts on iOS 27. Sign
the output with `shortcuts sign --mode anyone` (Tools/shortcut/build.sh) before shipping it.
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


def repeat_item(property_name, **extra):
    return {"Type": "Variable", "VariableName": "Repeat Item",
            "Aggrandizements": [{"Type": "WFPropertyVariableAggrandizement",
                                 "PropertyName": property_name, **extra}]}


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


podcasts, line, repeat_results, combined, encoded = (new_uuid() for _ in range(5))
repeat_group = new_uuid()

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
        action("is.workflow.actions.gettext", line,
               WFTextActionText=text([repeat_item("Feed URL"), "\t",
                                      repeat_item("Name", PropertyUserInfo="WFItemName")])),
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
