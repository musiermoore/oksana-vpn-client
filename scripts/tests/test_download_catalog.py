import importlib.util
import pathlib
import unittest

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


class TestCatalog(unittest.TestCase):
    def test_platform_versions_independent_preserve_previous(self):
        releases=[release('v0.2.2',catalog.NAMES['android'],'a'*64),release('windows-v0.2.3',catalog.NAMES['windows'],'b'*64),release('macos-v0.2.1',catalog.NAMES['macos'],'c'*64)]
        rows=catalog.choose(catalog.catalog_candidates(releases, metadata))
        self.assertEqual([(r['platform'],r['version']) for r in rows],[('android','0.2.2'),('windows','0.2.3'),('macos','0.2.1')])
        new=release('v0.2.4',catalog.NAMES['android'],'d'*64)
        changed=catalog.choose(catalog.catalog_candidates([new,*releases],metadata),rows)
        self.assertEqual(changed[1:],rows[1:])
        with self.assertRaises(ValueError): catalog.choose(catalog.catalog_candidates(releases,metadata),changed)
        self.assertEqual(catalog.previous_rows(catalog.render(changed)),changed)

    def test_unsigned_windows_and_mac_never_claim_signed(self):
        win=release('windows-v0.2.3',catalog.NAMES['windows_manual'],'a'*64,body='UNSIGNED – manual installation only')
        mac=release('macos-v0.2.3',catalog.NAMES['macos'],'b'*64)
        rows=catalog.catalog_candidates([win,mac],metadata)
        self.assertEqual([r['mode'] for r in rows],['unsigned-manual','macos-manual'])
        self.assertIn('Без подписи',catalog.render(rows))
        self.assertIn('не нотарифицирован',catalog.render(rows))
        self.assertEqual(catalog.catalog_candidates([mac],lambda *_:None),[])
        self.assertEqual(catalog.catalog_candidates([{**win,'body':''}],metadata),[])

    def test_ignore_unpublished_and_fail_closed_on_mismatched_metadata(self):
        draft=release('v0.2.2',catalog.NAMES['android'],'a'*64,draft=True)
        preview=release('v0.2.2-preview.1',catalog.NAMES['android'],'a'*64,prerelease=True)
        self.assertEqual(catalog.catalog_candidates([draft,preview],metadata),[])
        valid=release('v0.2.2',catalog.NAMES['android'],'a'*64)
        def wrong(r,n):
            m=metadata(r,n); m['releases'][0]['sha256']='b'*64; return m
        with self.assertRaises(ValueError): catalog.catalog_candidates([valid],wrong)
        with self.assertRaises(ValueError): catalog.choose(catalog.catalog_candidates([valid,release('v0.2.2',catalog.NAMES['android'],'b'*64)],metadata))

    def test_recover_only_verified_android_from_promoted_managed_catalog(self):
        old=release('v0.2.2',catalog.NAMES['android'],'a'*64)
        new=release('v0.2.3',catalog.NAMES['android'],'b'*64)
        prior=catalog.catalog_candidates([old], metadata)
        index={'tag_name':'latest','draft':False,'prerelease':False,'assets':[],
               'body':catalog.render(prior)}
        self.assertEqual(catalog.recovery_android_candidate(index,[old,new],metadata)['tag'],'v0.2.3')
        crlf={**index,'body':index['body'].replace('\n','\r\n')}
        self.assertEqual(catalog.recovery_android_candidate(crlf,[old,new],metadata)['tag'],'v0.2.3')
        with self.assertRaises(ValueError):
            catalog.recovery_android_candidate(index,[],metadata)
        with self.assertRaises(ValueError):
            catalog.recovery_android_candidate({**index,'body':'not managed'},[old],metadata)
        with self.assertRaises(ValueError):
            catalog.recovery_android_candidate({**index,'tag_name':'windows-v0.2.2'},[old],metadata)
        with self.assertRaises(ValueError):
            catalog.recovery_android_candidate(index,[release('v0.2.1',catalog.NAMES['android'],'c'*64)],metadata)

    def test_version_page_matches_only_its_version_and_preserves_notes(self):
        android={**release('v0.2.2',catalog.NAMES['android'],'a'*64,body='Original release notes\r\n'),'name':'Oksana VPN Android 0.2.2'}
        win=release('windows-v0.2.2',catalog.NAMES['windows_manual'],'b'*64,body='UNSIGNED manual installation only')
        mac=release('macos-v0.2.3',catalog.NAMES['macos'],'c'*64)
        rows=catalog.catalog_candidates([android,win,mac],metadata)
        title,body,selected=catalog.version_page_update(android,rows)
        self.assertEqual(title,'Oksana VPN 0.2.2')
        self.assertEqual([r['platform'] for r in selected],['android','windows'])
        self.assertIn('Original release notes',body)
        self.assertNotIn('macos-v0.2.3',body)
        self.assertIn('windows-v0.2.2',body)
        self.assertIn('Без подписи',body)
        self.assertEqual(catalog.version_page_update({**android,'body':body,'name':title},rows),(title,body,selected))
        matching_mac=release('macos-v0.2.2',catalog.NAMES['macos'],'d'*64)
        updated=catalog.catalog_candidates([android,win,mac,matching_mac],metadata)
        _,body2,selected2=catalog.version_page_update({**android,'body':body,'name':title},updated)
        self.assertEqual([r['platform'] for r in selected2],['android','windows','macos'])
        self.assertEqual(body2.count(catalog.VERSION_START),1)
        self.assertIn('Original release notes',body2)
        self.assertIn('macos-v0.2.2',body2)

    def test_version_page_rejects_removed_changed_or_corrupt_managed_assets(self):
        android=release('v1.0.0',catalog.NAMES['android'],'a'*64,body='notes')
        win=release('windows-v1.0.0',catalog.NAMES['windows'],'b'*64)
        rows=catalog.catalog_candidates([android,win],metadata)
        title,body,_=catalog.version_page_update(android,rows)
        with self.assertRaises(ValueError):
            catalog.version_page_update({**android,'body':body},rows[:1])
        with self.assertRaises(ValueError):
            catalog.version_page_update({**android,'body':body},[rows[0],{**rows[1],'sha256':'c'*64}])
        with self.assertRaises(ValueError):
            catalog.version_page_update({**android,'body':body.replace(catalog.VERSION_END,'')},rows)


if __name__=='__main__': unittest.main()
