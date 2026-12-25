#!/usr/bin/env python3
"""Create/verify a single signed Sparkle appcast for an independently released DMG."""
import argparse
import base64
import hashlib
import json
import pathlib
import plistlib
import re
import subprocess
import tempfile
import xml.etree.ElementTree as ET
from release_version import release_version

ROOT = pathlib.Path(__file__).resolve().parents[1]
ACCOUNT = 'ru.oksana1984.oksanaVpnDesktop.sparkle'
VERSION = '2.11.1'
TOOL_DIR = pathlib.Path.home()/'.config/oksana-vpn-signing/sparkle-tools'/VERSION/'bin'
SP = 'http://www.andymatuschak.org/xml-namespaces/sparkle'
OKS = 'https://github.com/musiermoore/oksana-vpn-client/update-metadata'
BASE = 'https://github.com/musiermoore/oksana-vpn-client/releases/download'
NAME = 'oksana-vpn-macos-arm64.dmg'
FEED_NAME = 'macos-appcast.xml'
PREFIX = bytes.fromhex('302a300506032b6570032100')
MARKER = b'<!-- sparkle-signatures:\n'
ET.register_namespace('sparkle',SP)
ET.register_namespace('oksana',OKS)


def public_key():
    info=plistlib.loads((ROOT/'app/macos/Runner/Info.plist').read_bytes())
    key=base64.b64decode(info['SUPublicEDKey'],validate=True)
    if len(key)!=32: raise ValueError('Invalid pinned Sparkle public key')
    return key


def build_for(version):
    if not re.fullmatch(r'(0|[1-9][0-9]{0,2})\.(0|[1-9][0-9]{0,2})\.(0|[1-9][0-9]{0,2})',version):
        raise ValueError('Invalid macOS version')
    a,b,c=map(int,version.split('.'))
    return a*1000000+b*1000+c+1


def archive_url(version):
    return f'{BASE}/macos-v{version}/{NAME}'


def make_xml(version, size, digest, archive_signature):
    rss=ET.Element('rss',{'version':'2.0'})
    channel=ET.SubElement(rss,'channel')
    ET.SubElement(channel,'title').text='Oksana VPN Client macOS'
    ET.SubElement(channel,'link').text='https://github.com/musiermoore/oksana-vpn-client/releases/tag/latest'
    item=ET.SubElement(channel,'item')
    ET.SubElement(item,'title').text=f'Oksana VPN Client {version}'
    ET.SubElement(item,f'{{{SP}}}version').text=str(build_for(version))
    ET.SubElement(item,f'{{{SP}}}shortVersionString').text=version
    ET.SubElement(item,f'{{{SP}}}minimumSystemVersion').text='12.0'
    ET.SubElement(item,f'{{{SP}}}hardwareRequirements').text='arm64'
    ET.SubElement(item,f'{{{OKS}}}sha256').text=digest
    ET.SubElement(item,'enclosure',{'url':archive_url(version),'length':str(size),
        'type':'application/octet-stream',f'{{{SP}}}edSignature':archive_signature})
    return ET.tostring(rss,encoding='utf-8',xml_declaration=True)


def validate_appcast(data: bytes, key: bytes, expected=None):
    """Verify the exact signed prefix, then constrain it to one official DMG."""
    if len(data)>65536 or data.count(MARKER)!=1 or len(key)!=32:
        raise ValueError('Invalid signed appcast')
    content, trailer=data.split(MARKER)
    match=re.fullmatch(rb'edSignature: ([A-Za-z0-9+/=]+)\nlength: ([0-9]+)\n-->\s*',trailer)
    if not match or int(match[2])!=len(content):
        raise ValueError('Invalid Sparkle feed signature trailer')
    signature=base64.b64decode(match[1],validate=True)
    if len(signature)!=64: raise ValueError('Invalid signature length')
    with tempfile.TemporaryDirectory() as tmp:
        root=pathlib.Path(tmp)
        (root/'pub.der').write_bytes(PREFIX+key)
        (root/'content').write_bytes(content)
        (root/'signature').write_bytes(signature)
        check=subprocess.run(['openssl','pkeyutl','-verify','-rawin','-pubin','-keyform','DER',
            '-inkey',str(root/'pub.der'),'-in',str(root/'content'),'-sigfile',str(root/'signature')],
            capture_output=True)
        if check.returncode: raise ValueError('Sparkle appcast signature does not match pinned key')
    if b'<!DOCTYPE' in content or b'<!ENTITY' in content:
        raise ValueError('Unsafe appcast XML')
    root=ET.fromstring(content)
    items=root.findall('./channel/item')
    if root.tag!='rss' or len(items)!=1: raise ValueError('Expected one stable appcast item')
    item=items[0]
    version=item.findtext(f'{{{SP}}}shortVersionString')
    build=build_for(version or '')
    enclosures=item.findall('enclosure')
    if len(enclosures)!=1: raise ValueError('Expected one DMG enclosure')
    enclosure=enclosures[0]
    size=int(enclosure.get('length','0'))
    digest=item.findtext(f'{{{OKS}}}sha256','')
    if (item.findtext(f'{{{SP}}}version')!=str(build) or
        item.findtext(f'{{{SP}}}minimumSystemVersion')!='12.0' or
        item.findtext(f'{{{SP}}}hardwareRequirements')!='arm64' or
        enclosure.get('url')!=archive_url(version) or
        not 0<size<=600*1024*1024 or not re.fullmatch('[a-f0-9]{64}',digest) or
        len(base64.b64decode(enclosure.get(f'{{{SP}}}edSignature',''),validate=True))!=64):
        raise ValueError('Sparkle appcast does not identify a canonical macOS installer')
    row={'version':version,'size':size,'sha256':digest,'url':archive_url(version)}
    if expected is not None and any(row[k]!=expected.get(k) for k in row):
        raise ValueError('Sparkle appcast does not match verified release metadata')
    return row


def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('dmg',type=pathlib.Path);p.add_argument('descriptor',type=pathlib.Path)
    args=p.parse_args()
    dmg=args.dmg;meta=json.loads(args.descriptor.read_text())
    version,build=release_version()
    with dmg.open('rb') as f: digest=hashlib.file_digest(f,'sha256').hexdigest()
    if dmg.name!=NAME or meta.get('version')!=version or meta.get('build')!=build or meta.get('sha256')!=digest or meta.get('size')!=dmg.stat().st_size:
        raise ValueError('DMG must match the verified local download descriptor')
    pin=public_key()
    tools=TOOL_DIR
    actual=base64.b64decode(subprocess.check_output([str(tools/'generate_keys'),'--account',ACCOUNT,'-p'],text=True).strip(),validate=True)
    if actual!=pin: raise ValueError('The local Sparkle key does not match the app public key')
    signature=subprocess.check_output([str(tools/'sign_update'),'--account',ACCOUNT,'-p',str(dmg)],text=True).strip()
    subprocess.run([str(tools/'sign_update'),'--account',ACCOUNT,'--verify',str(dmg),signature],check=True)
    with tempfile.TemporaryDirectory(dir=dmg.parent) as temp:
        xml=pathlib.Path(temp)/FEED_NAME
        xml.write_bytes(make_xml(version,meta['size'],digest,signature))
        subprocess.run([str(tools/'sign_update'),'--account',ACCOUNT,str(xml)],check=True)
        validate_appcast(xml.read_bytes(),pin,{'version':version,'size':meta['size'],'sha256':digest,'url':archive_url(version)})
        target=dmg.with_name(FEED_NAME);xml.replace(target)
    print('Signed Sparkle appcast:',target)


if __name__=='__main__': main()
