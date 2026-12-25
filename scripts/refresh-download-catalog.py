#!/usr/bin/env python3
"""Maintain the public stable download index and exact-version release notes. Never upload installers or update feeds."""
import argparse
import base64
import hashlib
import json
from pathlib import Path
import re
import subprocess
import tempfile

REPO = 'musiermoore/oksana-vpn-client'
BASE = f'https://github.com/{REPO}/releases'
MARKER = 'oksana-download-catalog-v1'
VERSION_START = '<!-- oksana-version-downloads-v1 -->'
VERSION_END = '<!-- /oksana-version-downloads-v1 -->'
VERSION_DATA = 'oksana-version-downloads-data-v1'
LEGACY_MAC_HASH = '7ef7b9712606bb38160887d38a49b43d7ae6e1610ff997a5e832d6b065e019b9'
LEGACY_WINDOWS_HASH = 'e6a928273d1d5eab33614561b0a1abf148d9f249dd9984733d3204912892ab9b'
NAMES = {'android':'oksana-vpn-android.apk', 'windows':'oksana-vpn-windows-x64-setup.exe',
         'windows_manual':'oksana-vpn-windows-x64-UNSIGNED-bootstrap.exe', 'macos':'oksana-vpn-macos-arm64.dmg'}
VERSION = r'(0|[1-9][0-9]{0,2})\.(0|[1-9][0-9]{0,2})\.(0|[1-9][0-9]{0,2})'


def parts(version):
    m = re.fullmatch(VERSION, version)
    if not m: raise ValueError(f'Invalid version: {version}')
    return tuple(map(int,m.groups()))


def build_number(version):
    a,b,c = parts(version)
    return a*1000000+b*1000+c+1


def gh(*args):
    return subprocess.check_output(['gh', *args], stderr=subprocess.PIPE)


def api(*args):
    return json.loads(gh('api', *args))


def asset_metadata(release, name):
    assets = [a for a in release.get('assets',[]) if a['name']==name]
    if not assets: return None
    if len(assets)!=1: raise ValueError('Ambiguous asset name')
    a=assets[0]; digest=a.get('digest','') or ''; url=f"{BASE}/download/{release['tag_name']}/{name}"
    if (a.get('state')!='uploaded' or type(a.get('size')) is not int or not 0<a['size']<=600*1024*1024 or
        not re.fullmatch(r'sha256:[a-f0-9]{64}',digest) or a.get('browser_download_url')!=url):
        raise ValueError(f'Unverified asset metadata: {name}')
    return {'name':name,'url':url,'size':a['size'],'sha256':digest.removeprefix('sha256:')}


def read_json_asset(release,name):
    a=asset_metadata(release,name)
    if a is None or a['size']>65536: return None
    data=gh('release','download',release['tag_name'],'--repo',REPO,'--pattern',name,'--output','-')
    if len(data)!=a['size'] or hashlib.sha256(data).hexdigest()!=a['sha256']:
        raise ValueError(f'Metadata digest mismatch: {name}')
    return json.loads(data)


def signed_candidate(release, platform, version, reader):
    a=asset_metadata(release,NAMES[platform])
    if a is None: return None
    m=reader(release,'manifest.json')
    if not isinstance(m,dict) or m.get('schema')!=1 or not isinstance(m.get('releases'),list): return None
    rows=[r for r in m['releases'] if isinstance(r,dict) and r.get('platform')==platform]
    if len(rows)!=1: return None
    r=rows[0]; arch,fmt=('universal','apk') if platform=='android' else ('x64','installer-exe')
    if not (r.get('version')==version and r.get('build')==build_number(version) and r.get('arch')==arch and r.get('format')==fmt and all(r.get(k)==a[k] for k in ('url','size','sha256'))):
        raise ValueError(f'Release manifest disagrees with {platform} asset')
    return {'platform':platform,'version':version,'tag':release['tag_name'],'mode':'signed',**a}


def catalog_candidates(releases, reader=read_json_asset):
    candidates=[]
    for r in releases:
        if r.get('draft') or r.get('prerelease'): continue
        tag=r['tag_name']
        match=re.fullmatch('v'+VERSION,tag)
        windows=re.fullmatch('windows-v'+VERSION,tag)
        mac=re.fullmatch('macos-v'+VERSION,tag)
        if not (match or windows or mac): continue
        version='.'.join((match or windows or mac).groups())
        if match:
            android=signed_candidate(r,'android',version,reader)
            if android: candidates.append(android)
            # Exact independently reviewed legacy bootstrap/DMG, attached to combined v0.2.1.
            if tag=='v0.2.1':
                legacy_win=asset_metadata(r,NAMES['windows_manual'])
                if legacy_win and legacy_win['sha256']==LEGACY_WINDOWS_HASH:
                    candidates.append({'platform':'windows','version':version,'tag':tag,'mode':'unsigned-manual',**legacy_win})
                legacy_mac=asset_metadata(r,NAMES['macos'])
                if legacy_mac and legacy_mac['sha256']==LEGACY_MAC_HASH:
                    candidates.append({'platform':'macos','version':version,'tag':tag,'mode':'macos-manual',**legacy_mac})
        if windows:
            signed=signed_candidate(r,'windows',version,reader)
            if signed: candidates.append(signed)
            else:
                a=asset_metadata(r,NAMES['windows_manual'])
                if a and 'unsigned' in (r.get('body') or '').lower() and 'manual installation only' in (r.get('body') or '').lower():
                    candidates.append({'platform':'windows','version':version,'tag':tag,'mode':'unsigned-manual',**a})
        if mac:
            a=asset_metadata(r,NAMES['macos'])
            if a:
                meta=reader(r,'macos-download.json')
                # Local verification descriptor, not a trusted update manifest.
                if (isinstance(meta,dict) and meta.get('schema')==1 and meta.get('version')==version and
                    meta.get('build')==build_number(version) and meta.get('arch')=='arm64' and
                    meta.get('manual_only') is True and meta.get('signing')=='adhoc-not-notarized' and meta.get('filename')==a['name'] and
                    meta.get('size')==a['size'] and meta.get('sha256')==a['sha256']):
                    candidates.append({'platform':'macos','version':version,'tag':tag,'mode':'macos-manual',**a})
    return candidates


def choose(candidates, previous=()):
    selected={}
    for row in candidates:
        p=row['platform']; current=selected.get(p)
        if current is None or parts(row['version'])>parts(current['version']): selected[p]=row
        elif row['version']==current['version'] and row['sha256']!=current['sha256']:
            raise ValueError(f'Ambiguous {p} version; refusing to replace same version with different bytes')
    # Never silently downgrade or replace a catalog entry with different bytes.
    for old in previous:
        new=selected.get(old['platform'])
        if not new or parts(new['version'])<parts(old['version']) or (new['version']==old['version'] and new['sha256']!=old['sha256']):
            raise ValueError('Catalog would lose or downgrade a previous verified platform; review manually')
    return [selected[p] for p in ('android','windows','macos') if p in selected]



def download_table(rows):
    names={'android':'Android 8+ (ARM64 / ARM32 / x86_64)','windows':'Windows x64','macos':'macOS Apple Silicon (ARM64)'}
    descriptions={'signed':'Подписан; обновление поддерживается','unsigned-manual':'**Без подписи Windows. Ручная установка с сайта**','macos-manual':'Ad-hoc; не нотарифицирован. Ручная установка'}
    lines=['| Платформа | Версия | Размер | Скачать | Подпись / установка |','| --- | --- | ---: | --- | --- |']
    for r in rows:
        lines.append(f"| {names[r['platform']]} | {r['version']} | {r['size']/1024/1024:.1f} МиБ | [Скачать]({r['url']}) | {descriptions[r['mode']]} |")
    return lines


def render(rows):
    lines=['## Скачать Oksana VPN Client','','Всегда используйте эту страницу, чтобы выбрать последнюю доступную версию для своего устройства. Каждая платформа обновляется независимо.','',*download_table(rows)]
    lines += ['', 'Архивы **Source code** ниже — исходный код, а не установщики. Используйте ссылки из таблицы.', '', 'Windows без подписи и macOS без нотарификации могут вызвать системное предупреждение. Не обходите предупреждение, если не доверяете источнику.', '', '### SHA-256 файлов', '']
    for r in rows: lines.append(f"- {r['platform']} {r['version']}: `{r['sha256']}`")
    lines += ['',f'<!-- {MARKER}',json.dumps(rows,ensure_ascii=False,separators=(',',':')),'-->','']
    return '\n'.join(lines)


def render_version_downloads(version, rows):
    if not rows or not any(r['platform']=='android' for r in rows) or any(r['version']!=version for r in rows):
        raise ValueError('A version page must contain its verified Android release and matching versions only')
    lines=[VERSION_START,f'## Скачать Oksana VPN Client {version}','',
           'Установщики именно этой версии. Если для платформы эта версия ещё не выпущена, её здесь нет.','',
           *download_table(rows),'',
           f'[Все актуальные версии для разных платформ]({BASE}/tag/latest).','',
           'Файлы с других платформ скачиваются из их собственных релизов. Windows без подписи и macOS без нотарификации могут вызвать системное предупреждение.','',
           '### SHA-256 файлов','']
    for row in rows: lines.append(f"- {row['platform']}: `{row['sha256']}`")
    lines.extend(['',f'<!-- {VERSION_DATA}',json.dumps(rows,ensure_ascii=False,separators=(',',':')),'-->',VERSION_END])
    return '\n'.join(lines)


def version_page_update(release, candidates):
    """Replace only our managed block, keeping original release notes intact."""
    tag=release['tag_name']
    if not re.fullmatch('v'+VERSION,tag) or release.get('draft') or release.get('prerelease'):
        raise ValueError('Only published stable plain-version pages can be refreshed')
    version=tag[1:]
    body=(release.get('body') or '').replace('\r\n','\n')
    pattern=re.escape(VERSION_START)+r'.*?'+re.escape(VERSION_END)
    matches=list(re.finditer(pattern,body,re.S))
    if body.count(VERSION_START)!=body.count(VERSION_END) or body.count(VERSION_START)>1 or len(matches)!=body.count(VERSION_START):
        raise ValueError('Unpaired or duplicate managed version documentation markers')
    prior=[]
    if matches:
        match=re.search(r'<!-- '+VERSION_DATA+r'\n(.*?)\n-->',matches[0][0],re.S)
        if not match: raise ValueError('Managed version block has no verified metadata')
        prior=json.loads(match[1])
        if not isinstance(prior,list) or any(not isinstance(r,dict) or r.get('version')!=version for r in prior):
            raise ValueError('Invalid managed version metadata')
    rows=choose([r for r in candidates if r['version']==version],prior)
    block=render_version_downloads(version,rows)
    if matches:
        body=body[:matches[0].start()]+block+body[matches[0].end():]
    else:
        body=block+'\n\n'+body if body.strip() else block+'\n'
    title=release.get('name') or f'Oksana VPN {version}'
    if title==f'Oksana VPN Android {version}': title=f'Oksana VPN {version}'
    return title,body,rows


def asset_fingerprint(release):
    return sorted((a['name'],a['size'],a.get('digest'),a.get('id')) for a in release.get('assets',[]))


def refresh_version_pages(releases, candidates, pointer):
    android_tags={r['tag'] for r in candidates if r['platform']=='android'}
    for release in releases:
        tag=release['tag_name']
        if tag not in android_tags: continue
        title,body,rows=version_page_update(release,candidates)
        original=(release.get('body') or '').replace('\r\n','\n')
        if body==original and title==release.get('name'): continue
        with tempfile.TemporaryDirectory() as temp:
            notes=Path(temp)/'notes.md'; notes.write_text(body,encoding='utf-8')
            gh('release','edit',tag,'--repo',REPO,'--title',title,'--notes-file',str(notes),
               '--latest' if tag==pointer[0] else '--latest=false')
        after=api(f'repos/{REPO}/releases/tags/{tag}')
        if (after.get('draft') or after.get('prerelease') or after['tag_name']!=tag or
            (after.get('body') or '').replace('\r\n','\n')!=body or
            after.get('name')!=title or asset_fingerprint(after)!=asset_fingerprint(release)):
            raise ValueError(f'Version page or unchanged asset verification failed: {tag}')
        if legacy_pointer()!=pointer:
            raise ValueError('Updating a version page changed the Android update pointer')
        print(f'Updated {BASE}/tag/{tag}: '+', '.join(r['platform'] for r in rows))


def previous_rows(body):
    m=re.search(r'<!-- '+MARKER+r'\r?\n(.*?)\r?\n-->',body or '',re.S)
    if not m: raise ValueError('Existing latest release is not a managed download catalog; refusing to overwrite')
    rows=json.loads(m[1]);
    if not isinstance(rows,list): raise ValueError('Invalid existing catalog')
    return rows


def legacy_pointer():
    release=api(f'repos/{REPO}/releases/latest')
    if release.get('draft') or release.get('prerelease') or not re.fullmatch('v'+VERSION,release['tag_name']):
        raise ValueError('GitHub Latest must remain a stable plain Android tag')
    manifest=asset_metadata(release,'manifest.json')
    if not manifest or not signed_candidate(release,'android',release['tag_name'][1:],read_json_asset):
        raise ValueError('Legacy Android Latest manifest unavailable or invalid')
    return release['tag_name'],manifest['sha256']


def recovery_android_candidate(index, releases, reader=read_json_asset):
    """Recover only a promoted managed index, never an arbitrary Latest release."""
    if (index.get('tag_name') != 'latest' or index.get('draft') or
        index.get('prerelease') or index.get('assets')):
        raise ValueError('Refusing to repair an unrecognized Latest release')
    prior = [r for r in previous_rows(index.get('body')) if r['platform']=='android']
    if len(prior) != 1:
        raise ValueError('Managed download index must contain a verified Android entry')
    candidates = []
    for release in releases:
        if release.get('draft') or release.get('prerelease'): continue
        if not re.fullmatch('v'+VERSION, release['tag_name']): continue
        row = signed_candidate(release, 'android', release['tag_name'][1:], reader)
        if row: candidates.append(row)
    rows = choose(candidates, prior)
    if len(rows) != 1:
        raise ValueError('No verified Android release to restore')
    return rows[0]


def repair_legacy_pointer():
    release = api(f'repos/{REPO}/releases/latest')
    if release.get('tag_name') != 'latest':
        return legacy_pointer()
    releases = [r for page in api(f'repos/{REPO}/releases?per_page=100','--paginate','--slurp') for r in page]
    candidate = recovery_android_candidate(release, releases)
    gh('release','edit',candidate['tag'],'--repo',REPO,'--latest')
    pointer = legacy_pointer()
    if pointer[0] != candidate['tag']:
        raise ValueError('Failed to restore the verified Android Latest release')
    print(f'Restored Android Latest: {pointer[0]}')
    return pointer


def refresh_macos_appcast(releases, selected):
    """Advance the separately signed Sparkle feed without changing Android metadata."""
    from macos_appcast import FEED_NAME, public_key, validate_appcast
    mac=next((row for row in selected if row['platform']=='macos'),None)
    if not mac: return
    release=next(r for r in releases if r['tag_name']==mac['tag'])
    asset=asset_metadata(release,FEED_NAME)
    if not asset:
        print('Newest macOS release is manual-only; no Sparkle feed change.')
        return
    if asset['size']>65536: raise ValueError('Sparkle appcast too large')
    data=gh('release','download',release['tag_name'],'--repo',REPO,
            '--pattern',FEED_NAME,'--output','-')
    if len(data)!=asset['size'] or hashlib.sha256(data).hexdigest()!=asset['sha256']:
        raise ValueError('Sparkle appcast asset metadata mismatch')
    key=public_key()
    row=validate_appcast(data,key,mac)
    endpoint=f'repos/{REPO}/contents/{FEED_NAME}'
    try:
        previous=api(endpoint+'?ref=update-feed')
    except subprocess.CalledProcessError as error:
        if b'HTTP 404' not in (error.stderr or b''): raise
        # Require the established feed branch; never create it from here.
        api(f'repos/{REPO}/git/ref/heads/update-feed')
        previous=None
    if previous is not None:
        old=base64.b64decode(previous['content'])
        prior=validate_appcast(old,key)
        if parts(row['version'])<parts(prior['version']):
            raise ValueError('Sparkle feed would downgrade')
        if row['version']==prior['version']:
            if old!=data: raise ValueError('Cannot change a published Sparkle appcast version')
            print('Sparkle feed already current.')
            return
    request={'branch':'update-feed','message':f"Publish signed macOS appcast {row['version']}",
             'content':base64.b64encode(data).decode()}
    if previous is not None: request['sha']=previous['sha']
    subprocess.check_output(['gh','api','--method','PUT',endpoint,'--input','-'],
                            input=json.dumps(request).encode(),stderr=subprocess.PIPE)
    uploaded=api(endpoint+'?ref=update-feed')
    if base64.b64decode(uploaded['content'])!=data:
        raise ValueError('Sparkle feed publication verification failed')
    print(f"Published signed Sparkle appcast for macOS {row['version']}")


def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('--apply',action='store_true',help='Create or edit public download page')
    p.add_argument('--repair-legacy-pointer',action='store_true',help='Restore verified Android Latest if the managed index was promoted')
    args=p.parse_args()
    if args.repair_legacy_pointer:
        repair_legacy_pointer()
        return
    pointer=repair_legacy_pointer() if args.apply else legacy_pointer()
    releases=[r for page in api(f'repos/{REPO}/releases?per_page=100','--paginate','--slurp') for r in page]
    existing=next((r for r in releases if r['tag_name']=='latest'),None)
    if existing and existing.get('assets'): raise ValueError('Managed catalog may not contain installer assets')
    prior=previous_rows(existing['body']) if existing else []
    candidates=catalog_candidates(releases)
    rows=choose(candidates,prior)
    if not rows or 'android' not in {r['platform'] for r in rows}: raise ValueError('Catalog has no verified Android release')
    body=render(rows)
    if not args.apply:
        print(body); return
    with tempfile.TemporaryDirectory() as temp:
        notes=Path(temp)/'notes.md'; notes.write_text(body,encoding='utf-8')
        if not existing:
            head=api(f'repos/{REPO}/git/ref/heads/main')['object']['sha']
            gh('release','create','latest','--repo',REPO,'--target',head,'--title','Latest downloads','--notes-file',str(notes),'--draft','--latest=false')
        # Never elect this index as GitHub's Latest; legacy Android must retain its manifest.
        gh('release','edit','latest','--repo',REPO,'--title','Latest downloads','--notes-file',str(notes),'--draft=false','--latest=false')
    page=api(f'repos/{REPO}/releases/tags/latest')
    if page.get('draft') or page.get('assets') or previous_rows(page['body'])!=rows or repair_legacy_pointer()!=pointer:
        raise ValueError('Catalog publication or unchanged legacy Latest verification failed')
    refresh_version_pages(releases,candidates,pointer)
    refresh_macos_appcast(releases,rows)
    print(f'Published {BASE}/tag/latest; GitHub Latest preserved: {pointer[0]}')
    print('Linked:', ', '.join(f"{r['platform']} {r['version']} ({r['mode']})" for r in rows))


if __name__=='__main__': main()
