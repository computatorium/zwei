local N <const> = _zwei_native

---`format(text)` pretty-prints JSON text: the result, or nil and why it isn't JSON.
return { encode = N.json_encode, decode = N.json_decode, format = function(s) return N.text_transform("json", s) end }
