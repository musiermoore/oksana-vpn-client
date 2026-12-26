import importlib.util
import pathlib
import subprocess
import unittest
from unittest.mock import patch

SCRIPTS = pathlib.Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location('catalog', SCRIPTS / 'refresh-download-catalog.py')
catalog = importlib.util.module_from_spec(spec)
spec.loader.exec_module(catalog)


def release(tag, name, digest, body='', **extra):
    url=f'{catalog.BASE}/download/{tag}/{name}'
    return {'tag_name':tag,'draft':False,'prerelease':False,'body':body,'assets':[{'name':name,'state':'uploaded','size':100,'digest':'sha256:'+digest,'browser_download_url':url}],**extra}


def metadata(r, name):
    a=r['assets'][0]; tag=r['tag_name']
    if name=='manifest.json':
        platform='windows' if tag.startswith('windows-') else 'android'
        version=tag.split('v')[-1]
        return {'schema':1,'releases':[{'platform':platform,'version':version,'build':catalog.build_number(version),'arch':'x64' if platform=='windows' else 'universal','format':'installer-exe' if platform=='windows' else 'apk','url':a['browser_download_url'],'size':a['size'],'sha256':a['digest'].split(':')[1]}]}
    if name=='macos-download.json':
        version=tag.split('v')[-1]
        return {'schema':1,'version':version,'build':catalog.build_number(version),'arch':'arm64','manual_only':True,'signing':'adhoc-not-notarized','filename':a['name'],'size':a['size'],'sha256':a['digest'].split(':')[1]}


def common(tag, body='', **extra):
    return {'tag_name':tag,'draft':False,'prerelease':False,'body':body,'assets':[], 'id':123,**extra}


class TestCatalog(unittest.TestCase):
    def test_platform_versions_independent_and_newest_common_latest(self):
        releases=[release('android-v0.2.2',catalog.NAMES['android'],'a'*64),release('windows-v0.2.3',catalog.NAMES['windows'],'b'*64),release('macos-v0.2.1',catalog.NAMES['macos'],'c'*64)]
        candidates=catalog.catalog_candidates(releases, metadata)
        plan, rows=catalog.page_plan(releases,candidates)
        self.assertEqual([(r['platform'],r['version']) for r in rows],[('android','0.2.2'),('windows','0.2.3'),('macos','0.2.1')])
        self.assertEqual([(page['tag_name'],latest) for page,_,_,_,latest in plan],[('v0.2.3',True),('v0.2.2',False),('v0.2.1',False)])
        self.assertEqual(catalog.previous_rows(plan[0][2]),rows)
        self.assertEqual(plan[0][2].count('| Платформа |'),1)
        self.assertEqual(catalog.read_rows(plan[0][2],catalog.VERSION_DATA),[rows[1]])
        self.assertNotIn('windows-v0.2.3',plan[1][2])
        new=release('android-v0.2.4',catalog.NAMES['android'],'d'*64)
        previous=common('v0.2.3',plan[0][2])
        next_plan,changed=catalog.page_plan([previous,new,*releases],catalog.catalog_candidates([new,*releases],metadata))
        self.assertEqual(changed[1:],rows[1:])
        self.assertEqual(next_plan[0][0]['tag_name'],'v0.2.4')
        old_page=next(row for row in next_plan if row[0]['tag_name']=='v0.2.3')
        self.assertNotIn(catalog.MARKER,old_page[2]); self.assertNotIn('android-v0.2.4',old_page[2])
        with self.assertRaises(ValueError): catalog.page_plan([common('v0.2.4',next_plan[0][2]),*releases],candidates)

    def test_unsigned_windows_and_mac_never_claim_os_signed(self):
        win=release('windows-v0.2.3',catalog.NAMES['windows_manual'],'a'*64,body='UNSIGNED – manual installation only')
        mac=release('macos-v0.2.3',catalog.NAMES['macos'],'b'*64)
        rows=catalog.catalog_candidates([win,mac],metadata)
        self.assertEqual([r['mode'] for r in rows],['unsigned-manual','macos-manual'])
        body=catalog.render_version_downloads('0.2.3',rows,rows)
        self.assertIn('Без подписи',body); self.assertIn('не нотарифицирован',body)
        self.assertEqual(catalog.catalog_candidates([mac],lambda *_:None),[])
        self.assertEqual(catalog.catalog_candidates([{**win,'body':''}],metadata),[])

    def test_ignore_unpublished_common_and_old_android_tags(self):
        draft=release('android-v0.2.2',catalog.NAMES['android'],'a'*64,draft=True)
        preview=release('android-v0.2.2-preview.1',catalog.NAMES['android'],'a'*64,prerelease=True)
        old=release('v0.2.1',catalog.NAMES['android'],'a'*64)
        self.assertEqual(catalog.catalog_candidates([draft,preview,old],metadata),[])
        valid=release('android-v0.2.2',catalog.NAMES['android'],'a'*64)
        def wrong(r,n):
            m=metadata(r,n); m['releases'][0]['sha256']='b'*64; return m
        with self.assertRaises(ValueError): catalog.catalog_candidates([valid],wrong)
        with self.assertRaises(ValueError): catalog.choose(catalog.catalog_candidates([valid,release('android-v0.2.2',catalog.NAMES['android'],'b'*64)],metadata))

    def test_existing_unmanaged_release_is_not_overwritten(self):
        old=release('v0.2.2',catalog.NAMES['android'],'a'*64)
        win=release('windows-v0.2.2',catalog.NAMES['windows'],'b'*64)
        mac=release('macos-v0.2.3',catalog.NAMES['macos'],'c'*64)
        rows=catalog.catalog_candidates([old,win,mac],metadata)
        plan,_=catalog.page_plan([old,win,mac],rows)
        self.assertEqual([page['tag_name'] for page,_,_,_,_ in plan],['v0.2.3'])
        with self.assertRaises(ValueError): catalog.page_plan([old,win],catalog.catalog_candidates([old,win],metadata))

    def test_version_page_same_version_and_preserves_notes(self):
        page=common('v0.2.2','Original release notes\r\n')
        android=release('android-v0.2.2',catalog.NAMES['android'],'a'*64)
        win=release('windows-v0.2.2',catalog.NAMES['windows_manual'],'b'*64,body='UNSIGNED manual installation only')
        mac=release('macos-v0.2.3',catalog.NAMES['macos'],'c'*64)
        rows=catalog.catalog_candidates([android,win,mac],metadata)
        title,body,selected=catalog.version_page_update(page,rows)
        self.assertEqual(title,'Oksana VPN 0.2.2')
        self.assertEqual([r['platform'] for r in selected],['android','windows'])
        self.assertIn('Original release notes',body); self.assertNotIn('macos-v0.2.3',body)
        self.assertEqual(catalog.version_page_update({**page,'body':body,'name':title},rows),(title,body,selected))
        matching=release('macos-v0.2.2',catalog.NAMES['macos'],'d'*64)
        updated=catalog.catalog_candidates([android,win,mac,matching],metadata)
        _,body2,selected2=catalog.version_page_update({**page,'body':body},updated)
        self.assertEqual([r['platform'] for r in selected2],['android','windows','macos'])
        self.assertEqual(body2.count(catalog.VERSION_START),1); self.assertIn('Original release notes',body2)

    def test_version_page_rejects_removed_changed_or_corrupt_managed_assets(self):
        page=common('v1.0.0','notes')
        android=release('android-v1.0.0',catalog.NAMES['android'],'a'*64)
        win=release('windows-v1.0.0',catalog.NAMES['windows'],'b'*64)
        rows=catalog.catalog_candidates([android,win],metadata)
        _,body,_=catalog.version_page_update(page,rows)
        with self.assertRaises(ValueError): catalog.version_page_update({**page,'body':body},rows[:1])
        with self.assertRaises(ValueError): catalog.version_page_update({**page,'body':body},[rows[0],{**rows[1],'sha256':'c'*64}])
        with self.assertRaises(ValueError): catalog.version_page_update({**page,'body':body.replace(catalog.VERSION_END,'')},rows)

    def test_tag_matches_exact_platform_commit_never_moves(self):
        rows=[{'tag':'android-v1.2.3'},{'tag':'windows-v1.2.3'}]
        sha='a'*40
        with patch.object(catalog,'tag_commit',side_effect=[sha,sha,sha]),patch.object(catalog,'api',return_value={'status':'ahead'}),patch.object(catalog,'gh') as gh:
            catalog.ensure_common_tag('v1.2.3',rows); gh.assert_not_called()
        with patch.object(catalog,'tag_commit',side_effect=[sha,'b'*40]):
            with self.assertRaises(ValueError): catalog.ensure_common_tag('v1.2.3',rows)
        with patch.object(catalog,'tag_commit',side_effect=[sha,sha,'b'*40]),patch.object(catalog,'api',return_value={'status':'identical'}),patch.object(catalog,'gh') as gh:
            with self.assertRaises(ValueError): catalog.ensure_common_tag('v1.2.3',rows)
            gh.assert_not_called()
        missing=subprocess.CalledProcessError(1,['gh'],stderr=b'HTTP 404')
        with patch.object(catalog,'tag_commit',side_effect=[sha,sha,missing,sha]),patch.object(catalog,'api',return_value={'status':'ahead'}),patch.object(catalog,'gh') as gh:
            catalog.ensure_common_tag('v1.2.3',rows)
            gh.assert_called_once_with('api','--method','POST',f'repos/{catalog.REPO}/git/refs','-f','ref=refs/tags/v1.2.3','-f',f'sha={sha}')

    def test_publisher_promotes_common_only_and_no_uploaded_assets(self):
        android=release('android-v1.2.3',catalog.NAMES['android'],'a'*64)
        win=release('windows-v1.2.4',catalog.NAMES['windows'],'b'*64)
        candidates=catalog.catalog_candidates([android,win],metadata)
        plan,_=catalog.page_plan([android,win],candidates)
        calls=[]; results={}
        def fake_gh(*args):
            calls.append(args)
            if args[:2]==('release','edit'):
                tag=args[2]; path=args[args.index('--notes-file')+1]
                results[tag]=common(tag,pathlib.Path(path).read_text(),name=args[args.index('--title')+1])
        def fake_api(path):
            if path.endswith('/latest'): return {'tag_name':'v1.2.4'}
            return results[path.split('/')[-1]]
        with patch.object(catalog,'ensure_common_tag'),patch.object(catalog,'gh',side_effect=fake_gh),patch.object(catalog,'api',side_effect=fake_api):
            catalog.publish_common_pages(plan)
        edits=[call for call in calls if call[:2]==('release','edit')]
        self.assertEqual([call[2] for call in edits],['v1.2.4','v1.2.3'])
        self.assertIn('--latest',edits[0]); self.assertIn('--latest=false',edits[1]); self.assertFalse(any(call[:2]==('release','upload') for call in calls))

if __name__=='__main__': unittest.main()
