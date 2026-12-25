"""Input layouts (input-layouts/): every layout validates, the validator catches the mistakes
SCHEMA.md names, and the iOS app's mapping step (Limelight/Input/InputLayout.c) passes its tests
in input-layouts/tests/test_engine.c and knows the same names as validate.py.

  python -m unittest discover -s wow-helper/tests -p 'test_*.py'
"""
import copy, importlib.util, json, os, shutil, subprocess, tempfile, unittest

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
LAYOUTS = os.path.join(ROOT, 'input-layouts')
INPUT = os.path.join(ROOT, 'Limelight', 'Input')

# by path: companion-packs has a validate.py too
_spec = importlib.util.spec_from_file_location('input_layouts_validate', os.path.join(LAYOUTS, 'validate.py'))
validate = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(validate)


def example():
    with open(os.path.join(LAYOUTS, 'layouts', 'example.json'), encoding='utf-8') as fh:
        return json.load(fh)


class EveryLayoutValidates(unittest.TestCase):
    def test_all_layouts(self):
        files = validate.layout_files()
        self.assertIn('example.json', [os.path.basename(f) for f in files])
        for f in files:
            with self.subTest(layout=os.path.basename(f)):
                self.assertEqual(validate.check_file(f), [])

    def test_with_jsonschema_too(self):
        try:
            import jsonschema
        except ImportError:
            self.skipTest('jsonschema not installed')
        jsonschema.validate(example(), validate.load_schema())


class ValidatorCatches(unittest.TestCase):
    def errors(self, change):
        layout = example()
        change(layout)
        return validate.check_layout(layout)

    def assertCaught(self, change, text):
        errs = self.errors(change)
        self.assertTrue(any(text in e for e in errs), errs)

    def test_example_is_clean(self):
        self.assertEqual(self.errors(lambda l: None), [])

    def test_unknown_button(self):
        self.assertCaught(lambda l: l['bindings'].update(z={'pad': 'a'}), 'z')

    def test_unknown_pad_target(self):
        self.assertCaught(lambda l: l['bindings'].update(a={'pad': 'lb+zz'}), "'zz' is not a button")

    def test_unknown_key(self):
        self.assertCaught(lambda l: l['bindings'].update(a={'key': 'lctrl+f13'}), "'f13' is not a key name")

    def test_too_many_keys(self):
        self.assertCaught(lambda l: l['bindings'].update(a={'key': 'lctrl+lalt+lshift+lwin+a'}), 'at most 4')

    def test_two_kinds_in_one_binding(self):
        self.assertTrue(self.errors(lambda l: l['bindings'].update(a={'pad': 'b', 'key': 'm'})))

    def test_unknown_mouse_button(self):
        self.assertTrue(self.errors(lambda l: l['bindings'].update(a={'mouse': 'mouse4'})))

    def test_unknown_device(self):
        self.assertTrue(self.errors(lambda l: l.update(devices=['ipad'])))

    def test_later_phase_fields_are_not_accepted_yet(self):
        self.assertTrue(self.errors(lambda l: l['bindings'].update(a={'pad': 'b', 'turbo': 15})))
        self.assertTrue(self.errors(lambda l: l.update(chords=[])))

    def test_two_layers_on_one_hold(self):
        def change(l):
            extra = copy.deepcopy(l['layers'][0])
            extra['id'] = 'other'
            l['layers'].append(extra)
        self.assertCaught(change, 'already holds')

    def test_duplicate_layer_id(self):
        def change(l):
            extra = copy.deepcopy(l['layers'][0])
            extra['hold'] = 'rb'
            del extra['bindings']['rb']
            l['layers'].append(extra)
        self.assertCaught(change, 'already used')

    def test_hold_button_bound_in_base(self):
        self.assertCaught(lambda l: l['bindings'].update(lb={'key': 'q'}), 'never fires')

    def test_hold_button_bound_in_a_layer(self):
        self.assertCaught(lambda l: l['layers'][0]['bindings'].update(lb={'key': 'q'}), 'never pressed through')

    def test_id_must_match_file_name(self):
        with tempfile.TemporaryDirectory() as d:
            path = os.path.join(d, 'other.json')
            with open(path, 'w', encoding='utf-8') as fh:
                json.dump(example(), fh)
            self.assertTrue(any('file name' in e for e in validate.check_file(path)))


@unittest.skipUnless(shutil.which('cc'), 'no C compiler')
class IosMappingStep(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.dir = tempfile.mkdtemp()
        cls.exe = os.path.join(cls.dir, 'test_engine')
        subprocess.run(['cc', '-std=c99', '-Wall', '-Wextra', '-Werror', '-I', INPUT, '-o', cls.exe,
                        os.path.join(LAYOUTS, 'tests', 'test_engine.c'), os.path.join(INPUT, 'InputLayout.c')],
                       check=True, capture_output=True, text=True)

    @classmethod
    def tearDownClass(cls):
        shutil.rmtree(cls.dir, ignore_errors=True)

    def codes(self, mode, names):
        out = subprocess.run([self.exe, mode, *names], check=True, capture_output=True, text=True).stdout
        return {n: int(c) for n, c in (line.split() for line in out.splitlines())}

    def test_engine_tests_pass(self):
        r = subprocess.run([self.exe], capture_output=True, text=True)
        self.assertEqual(r.returncode, 0, r.stdout)
        self.assertIn('input layout engine: ok', r.stdout)

    def test_same_key_names_as_the_validator(self):
        self.assertEqual(self.codes('--key', list(validate.KEYS)), validate.KEYS)

    def test_same_button_names_as_the_validator(self):
        got = self.codes('--button', validate.BUTTONS)
        self.assertEqual([n for n, c in got.items() if c == 0], [])
        self.assertEqual(len(set(got.values())), len(validate.BUTTONS))

    def test_unknown_names_are_zero(self):
        self.assertEqual(self.codes('--key', ['f13', 'nope']), {'f13': 0, 'nope': 0})
