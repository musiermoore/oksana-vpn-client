#!/usr/bin/env python3
"""Publish common version pages from independently verified platform releases."""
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
MARKER = 'oksana-download-catalog-v2'
VERSION_START = '<!-- oksana-version-downloads-v2 -->'
VERSION_END = '<!-- /oksana-version-downloads-v2 -->'
VERSION_DATA = 'oksana-version-downloads-data-v2'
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
        match=re.fullmatch('android-v'+VERSION,tag)
        windows=re.fullmatch('windows-v'+VERSION,tag)
        mac=re.fullmatch('macos-v'+VERSION,tag)
        if not (match or windows or mac): continue
        version='.'.join((match or windows or mac).groups())
        if match:
            android=signed_candidate(r,'android',version,reader)
            if android: candidates.append(android)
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


def data_block(marker, rows):
    return f'<!-- {marker}\n'+json.dumps(rows,ensure_ascii=False,separators=(',',':'))+'\n-->'


def read_rows(body, marker):
    matches=re.findall(r'<!-- '+re.escape(marker)+r'\r?\n(.*?)\r?\n-->',body or '',re.S)
    if len(matches)!=1: raise ValueError('Missing or ambiguous managed release metadata')
    rows=json.loads(matches[0])
    if not isinstance(rows,list) or not rows or any(not isinstance(r,dict) for r in rows):
        raise ValueError('Invalid managed release metadata')
    return rows


def previous_rows(body):
    return read_rows(body, MARKER)


def render_version_downloads(version, rows, latest_rows=None):
    if not rows or any(r['version']!=version for r in rows):
        raise ValueError('A version page requires matching verified platform releases')
    lines=[VERSION_START,f'## Скачать Oksana VPN Client {version}','']
    visible=latest_rows if latest_rows is not None else rows
    if latest_rows is not None:
        if max(parts(row['version']) for row in latest_rows)!=parts(version):
            raise ValueError('Latest common version must match the newest platform release')
        lines += ['Последние доступные версии для каждой платформы. Платформы обновляются независимо.','',*download_table(visible)]
        if visible!=rows:
            lines += ['',f'### Установщики версии {version}','',*download_table(rows)]
        lines += ['', data_block(MARKER,visible)]
    else:
        lines += ['Установщики именно этой версии. Если для платформы эта версия ещё не выпущена, её здесь нет.','',*download_table(rows),'',f'[Все актуальные версии]({BASE}/latest).']
    lines += ['', 'Архивы **Source code** — исходный код, а не установщики. Windows без подписи и macOS без нотарификации могут вызвать системное предупреждение.', '', '### SHA-256 файлов','']
    for row in visible: lines.append(f"- {row['platform']} {row['version']}: `{row['sha256']}`")
    lines += ['',data_block(VERSION_DATA,rows),VERSION_END]
    return '\n'.join(lines)


def version_page_update(release, candidates, latest_rows=None):
    """Replace only our managed block, keeping any owner-authored notes intact."""
    tag=release['tag_name']
    if not re.fullmatch('v'+VERSION,tag) or release.get('prerelease') or release.get('assets'):
        raise ValueError('Common release must be a plain version page without assets')
    version=tag[1:]
    body=(release.get('body') or '').replace('\r\n','\n')
    pattern=re.escape(VERSION_START)+r'.*?'+re.escape(VERSION_END)
    matches=list(re.finditer(pattern,body,re.S))
    if body.count(VERSION_START)!=body.count(VERSION_END) or body.count(VERSION_START)>1 or len(matches)!=body.count(VERSION_START):
        raise ValueError('Unpaired or duplicate managed version documentation markers')
    prior=read_rows(matches[0][0],VERSION_DATA) if matches else []
    if any(r.get('version')!=version for r in prior): raise ValueError('Invalid previous version metadata')
    rows=choose([r for r in candidates if r['version']==version],prior)
    block=render_version_downloads(version,rows,latest_rows)
    if matches:
        body=body[:matches[0].start()]+block+body[matches[0].end():]
    else:
        body=block+'\n\n'+body if body.strip() else block+'\n'
    return f'Oksana VPN {version}',body,rows


def tag_commit(tag):
    ref=api(f'repos/{REPO}/git/ref/tags/{tag}')['object']
    while ref['type']=='tag':
        ref=api(f"repos/{REPO}/git/tags/{ref['sha']}")['object']
    if ref['type']!='commit' or not re.fullmatch('[a-f0-9]{40}',ref['sha']):
        raise ValueError(f'Tag does not resolve to a commit: {tag}')
    return ref['sha']


def ensure_common_tag(tag, rows):
    # All builds sharing a new version must be built from the same source.
    commits={tag_commit(row['tag']) for row in rows}
    if len(commits)!=1: raise ValueError(f'Platform tags for {tag} point to different commits')
    sha=commits.pop()
    comparison=api(f'repos/{REPO}/compare/{sha}...main')
    if comparison.get('status') not in ('ahead','identical'):
        raise ValueError(f'Platform tags for {tag} must be in main history')
    try:
        current=tag_commit(tag)
    except subprocess.CalledProcessError as error:
        if b'HTTP 404' not in (error.stderr or b''): raise
        # Normally hosted CI reserved this exact tag before builds. Local Mac
        # releases may create it here if GitHub permits the exact commit.
        gh('api','--method','POST',f'repos/{REPO}/git/refs','-f',f'ref=refs/tags/{tag}','-f',f'sha={sha}')
        current=tag_commit(tag)
    if current!=sha: raise ValueError(f'Common tag {tag} must point to the exact platform source commit')


def page_plan(releases, candidates):
    """Compute common pages without mutating unrelated historical releases."""
    existing={r['tag_name']:r for r in releases if re.fullmatch('v'+VERSION,r['tag_name'])}
    # The catalog's latest published version is authoritative even if a
    # maintainer accidentally promoted another release in the GitHub UI.
    prior_pages=[r for r in existing.values() if not r.get('draft') and
                 not r.get('prerelease') and MARKER in (r.get('body') or '')]
    prior_page=max(prior_pages,key=lambda r:parts(r['tag_name'][1:]),default=None)
    prior=previous_rows(prior_page['body']) if prior_page else []
    if prior and max(parts(r['version']) for r in prior)!=parts(prior_page['tag_name'][1:]):
        raise ValueError('Previous catalog version mismatch')
    selected=choose(candidates,prior)
    if not selected: raise ValueError('No verified platform releases')
    newest=max((r['version'] for r in selected),key=parts)
    versions=sorted({r['version'] for r in candidates},key=parts,reverse=True)
    result=[]
    if prior_page and parts(prior_page['tag_name'][1:])>parts(newest):
        raise ValueError('Common Latest cannot move backwards')
    for version in versions:
        tag=f'v{version}'
        old=existing.get(tag)
        managed=old is not None and VERSION_START in (old.get('body') or '')
        if old is not None and not managed:
            # Never overwrite a release with its own assets or foreign notes.
            if version==newest:
                raise ValueError(f'{tag} is already occupied by an unmanaged release; publish a new version')
            continue
        page=old or {'tag_name':tag,'draft':True,'prerelease':False,'assets':[],'body':''}
        title,body,exact=version_page_update(page,candidates,selected if version==newest else None)
        result.append((page,title,body,exact,version==newest))
    return result,selected


def validate_common_tags(plan):
    for page,_,_,exact,_ in plan:
        ensure_common_tag(page['tag_name'],exact)


def publish_common_pages(plan, current_latest=None):
    # The plan is newest-first: promote the new page before demoting old pages.
    latest_tag=next(page['tag_name'] for page,_,_,_,latest in plan if latest)
    for page,title,body,exact,latest in plan:
        tag=page['tag_name']
        if (page.get('id') and not page.get('draft') and page.get('name')==title and
            (page.get('body') or '').replace('\r\n','\n')==body and
            (tag==current_latest)==latest):
            continue
        with tempfile.TemporaryDirectory() as temp:
            notes=Path(temp)/'notes.md'; notes.write_text(body,encoding='utf-8')
            if not page.get('id'):
                gh('release','create',tag,'--repo',REPO,'--verify-tag','--draft','--latest=false','--title',title,'--notes-file',str(notes))
            gh('release','edit',tag,'--repo',REPO,'--title',title,'--notes-file',str(notes),'--draft=false','--latest' if latest else '--latest=false')
        after=api(f'repos/{REPO}/releases/tags/{tag}')
        if (after.get('draft') or after.get('prerelease') or after.get('assets') or after['tag_name']!=tag or
            (after.get('body') or '').replace('\r\n','\n')!=body or after.get('name')!=title):
            raise ValueError(f'Common page verification failed: {tag}')
        if latest: current_latest=tag
        print(f'Published {BASE}/tag/{tag}: '+', '.join(r['platform'] for r in exact))
    if api(f'repos/{REPO}/releases/latest')['tag_name']!=latest_tag:
        raise ValueError('GitHub Latest did not resolve to the newest common version')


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
    p.add_argument('--apply',action='store_true',help='Create or edit common version release pages')
    args=p.parse_args()
    releases=[r for page in api(f'repos/{REPO}/releases?per_page=100','--paginate','--slurp') for r in page]
    try:
        latest=api(f'repos/{REPO}/releases/latest')
    except subprocess.CalledProcessError as error:
        if b'HTTP 404' not in (error.stderr or b''): raise
        latest=None
    candidates=catalog_candidates(releases)
    plan,rows=page_plan(releases,candidates)
    if not args.apply:
        for page,_,body,_,is_latest in plan:
            if is_latest: print(page['tag_name'],body)
        return
    validate_common_tags(plan)
    refresh_macos_appcast(releases,rows)
    publish_common_pages(plan, latest['tag_name'] if latest else None)
    print(f'Latest downloads: {BASE}/latest')
    print('Linked:', ', '.join(f"{r['platform']} {r['version']} ({r['mode']})" for r in rows))


if __name__=='__main__': main()
