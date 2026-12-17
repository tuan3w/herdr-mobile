"""Shell for the combined variants: write(path, title, body, font_link, family)."""
from kit_u import svg, I, C

def write(path, title, body, font_link, family, w=390, h=844, bg=C["bg"], extra_css=""):
    html = f'''<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<title>{title}</title>
<script src="./support.js"></script>
</head>
<body>
<x-dc>
<helmet>
{font_link}
<style>
body{{margin:0}}
a{{color:inherit}}
button{{font:inherit;cursor:pointer}}
{extra_css}
</style>
</helmet>
<div style="width: {w}px; height: {h}px; box-sizing: border-box; overflow: hidden; position: relative; background: {bg}; color: {C['tx']}; font-family: {family}; font-size: 15px; line-height: 1.4">
{body}
</div>
</x-dc>
<script type="text/x-dc" data-dc-script data-props='{{"$preview":{{"width":{w},"height":{h}}}}}'>
class Component extends DCLogic {{
renderVals() {{ return {{}}; }}
}}
</script>
</body>
</html>
'''
    open(path, "w").write(html)
