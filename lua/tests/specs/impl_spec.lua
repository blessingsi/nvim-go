local impl = require('go.impl')

describe('GoImpl argument parsing', function()
    it('parses interface only form', function()
        local parsed = impl._parse_args({ 'io.Reader' })

        assert.are.same(
            { interface = 'io.Reader', receiver = nil },
            parsed
        )
    end)

    it('parses interface and explicit receiver form', function()
        local parsed = impl._parse_args({ 'io.Reader', '*Buffer' })

        assert.are.same(
            { interface = 'io.Reader', receiver = '*Buffer' },
            parsed
        )
    end)

    it('rejects missing interface', function()
        assert.has_error(function()
            impl._parse_args({})
        end, 'GoImpl requires an interface name')
    end)

    it('rejects too many arguments', function()
        assert.has_error(function()
            impl._parse_args({ 'io.Reader', '*Buffer', 'extra' })
        end, 'GoImpl accepts at most interface and receiver')
    end)
end)

describe('GoImpl receiver inference', function()
    it('prefers pointer receivers when methods already use pointers', function()
        local receiver = impl._infer_receiver_from_lines('Buffer', {
            'func (b *Buffer) Read(p []byte) (int, error) {',
            'func (b *Buffer) Write(p []byte) (int, error) {',
        })

        assert.are.same('*Buffer', receiver)
    end)

    it('uses value receivers when methods are value based', function()
        local receiver = impl._infer_receiver_from_lines('Buffer', {
            'func (b Buffer) String() string {',
        })

        assert.are.same('Buffer', receiver)
    end)

    it('falls back to pointer receivers when no methods exist', function()
        local receiver = impl._infer_receiver_from_lines('Buffer', {
            'type Buffer struct {',
            '}',
        })

        assert.are.same('*Buffer', receiver)
    end)

    it('lets explicit receiver override inferred form', function()
        local receiver = impl._resolve_receiver('*Custom', 'Buffer', {
            'func (b Buffer) String() string {',
        })

        assert.are.same('*Custom', receiver)
    end)
end)

describe('GoImpl receiver spec building', function()
    it('builds a pointer receiver spec for impl', function()
        assert.are.same('b *Buffer', impl._build_receiver_spec('*Buffer'))
    end)

    it('builds a value receiver spec for impl', function()
        assert.are.same('b Buffer', impl._build_receiver_spec('Buffer'))
    end)

    it('handles qualified receiver types', function()
        assert.are.same('b *pkg.Buffer', impl._build_receiver_spec('*pkg.Buffer'))
    end)
end)

describe('GoImpl buffer helpers', function()
    it('finds enclosing type from method context', function()
        local type_name = impl._find_enclosing_type({
            'package reader',
            '',
            'func (b *Buffer) Read(p []byte) (int, error) {',
            '\treturn 0, nil',
            '}',
        }, 4)

        assert.are.same('Buffer', type_name)
    end)

    it('finds insertion line at the end of a type block', function()
        local line = impl._insertion_line('Buffer', {
            'package reader',
            '',
            'type Buffer struct {',
            '\tbuf []byte',
            '}',
        }, 3)

        assert.are.same(5, line)
    end)

    it('finds a nearby type below the cursor when needed', function()
        local type_name = impl._find_enclosing_type({
            'package reader',
            '',
            'type Buffer struct {',
            '}',
        }, 1)

        assert.are.same('Buffer', type_name)
    end)
end)
