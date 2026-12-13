---@meta

---@alias zwei.DesignerValue boolean|number|string
---@alias zwei.DesignerEvent "none"|"continue"|"submit"|"cancel"

---@class zwei.DesignerNode
---@field id string Unique in the tree
---@field kind string Kind from zwei.designer.catalog()
---@field props table<string, zwei.DesignerValue|string[]>
---@field children zwei.DesignerNode[]

---@class zwei.DesignerProperty
---@field key string
---@field title string
---@field type "bool"|"number"|"string"|"enum"|"list"
---@field default (zwei.DesignerValue|string[])?
---@field choices string[]?
---@field min number?
---@field max number?
---@field step number?
---@field hint string?

---@class zwei.DesignerComponent
---@field kind string
---@field title string
---@field group string
---@field icon string Bare SF Symbol name
---@field container boolean
---@field properties zwei.DesignerProperty[]
---@field events {key: string, title: string, choices: zwei.DesignerEvent[]}[]

---@class zwei.DesignerPreview
---@field opened true
---@field app integer
---@field view {title: string, depth: integer, text: string, placeholder: string, data: {kind: "app", app: integer, icon: zwei.Icon, input: boolean}}

---@class zwei.DesignerResult
---@field status "open"|"submitted"|"cancelled"|"unknown"
---@field values table<string, zwei.DesignerValue>? Only present after submission

---@class zwei.designer
zwei.designer = {}

---@return zwei.DesignerComponent[]
function zwei.designer.catalog() end

---Read the form tree from the Designed Form block's `design` argument, or from an older `zwei:designer v1` comment.
---@param source string
---@return zwei.DesignerNode? tree, string? error
function zwei.designer.read(source) end

---Preserve unchanged source or store the tree as Lua in the Designed Form block. Scaffold an empty source using the root panel title.
---@param source string
---@param tree zwei.DesignerNode
---@param opts {scaffold: boolean?}?
---@return string? source, string? error
function zwei.designer.write(source, tree, opts) end

---Open a local preview in the launcher Stage.
---@param tree zwei.DesignerNode
---@return zwei.DesignerPreview? preview, string? error
function zwei.designer.preview(tree) end

---@param app integer
---@return zwei.DesignerResult
function zwei.designer.result(app) end

return zwei.designer
