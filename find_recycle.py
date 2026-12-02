import re, sys, xml.etree.ElementTree as ET
if len(sys.argv) < 2:
    sys.exit(0)
root = ET.parse(sys.argv[1]).getroot()
for n in root.iter():
    d = n.attrib.get('content-desc', '') or ''
    t = n.attrib.get('text', '') or ''
    b = n.attrib.get('bounds', '')
    if ('\u56de\u6536' in (d + t)) and b:
        m = re.match(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]', b)
        if m:
            cx = (int(m.group(1)) + int(m.group(3))) // 2
            cy = (int(m.group(2)) + int(m.group(4))) // 2
            print(str(cx) + ',' + str(cy))
            break
