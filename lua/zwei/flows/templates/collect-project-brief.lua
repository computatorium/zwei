local flow = require "zwei.flow"
local f = flow.new { name = "Collect Project Brief", icon = "list.bullet.rectangle", summary = "Collect project details in a designed form and turn the submitted values into a brief" }

local start = f:command { "Collect Project Brief" }
local form = f:designer_form {}
local brief = f:text {
  [[
Project: {input.project}
Priority: {input.priority}
Estimated hours: {input.hours}
Review requested: {input.review}]],
}
local show = f:show { "Project Brief" }

--[===[ zwei:designer v1
{
  "props": {
    "title": "Project Intake",
    "width": 520,
    "pad": 22,
    "gap": 14
  },
  "children": [
    {
      "props": {
        "style": "caption",
        "text": "Enter the project details to make a brief."
      },
      "children": [],
      "kind": "text",
      "id": "summary"
    },
    {
      "props": {
        "pad": 14,
        "style": "glass",
        "gap": 12
      },
      "children": [
        {
          "props": {
            "on_submit": "submit",
            "label": "Project name",
            "bind": "project",
            "placeholder": "Website refresh"
          },
          "children": [],
          "kind": "field",
          "id": "name"
        },
        {
          "props": {
            "choices": [
              "Normal",
              "High"
            ],
            "label": "Priority",
            "bind": "priority"
          },
          "children": [],
          "kind": "segmented",
          "id": "priority"
        },
        {
          "props": {
            "value": 2,
            "max": 100,
            "label": "Estimated hours",
            "bind": "hours",
            "min": 0
          },
          "children": [],
          "kind": "stepper",
          "id": "hours"
        },
        {
          "props": {
            "value": false,
            "label": "Request a review",
            "bind": "review"
          },
          "children": [],
          "kind": "toggle",
          "id": "review"
        }
      ],
      "kind": "card",
      "id": "details"
    },
    {
      "props": {
        "gap": 8
      },
      "children": [
        {
          "props": {
            "grow": true
          },
          "children": [],
          "kind": "spacer",
          "id": "space"
        },
        {
          "props": {
            "label": "Cancel",
            "on_click": "cancel"
          },
          "children": [],
          "kind": "button",
          "id": "cancel"
        },
        {
          "props": {
            "label": "Create Brief",
            "style": "primary",
            "on_click": "submit"
          },
          "children": [],
          "kind": "button",
          "id": "submit"
        }
      ],
      "kind": "row",
      "id": "buttons"
    }
  ],
  "kind": "col",
  "id": "root"
}
]===]
do end

f:wire(start, form, brief, show)

return f

--[[ zwei:layout
start 80 140
form 330 140
brief 580 140
show 830 140
]]
