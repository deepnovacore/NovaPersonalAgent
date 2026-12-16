import tseslint from 'typescript-eslint'

export default tseslint.config(
  {
    ignores: [
      '**/dist/**',
      '**/node_modules/**',
      'thirdparty/**',
      '.worktrees/**',
      'clients/desktop/build/**',
    ],
  },
  {
    files: ['runtime/**/*.ts'],
    extends: [
      ...tseslint.configs.recommendedTypeChecked,
      ...tseslint.configs.stylisticTypeChecked,
    ],
    languageOptions: {
      parserOptions: {
        projectService: true,
        tsconfigRootDir: import.meta.dirname,
      },
    },
    rules: {
      '@typescript-eslint/consistent-type-imports': 'error',
      // Dropping fields by rest-destructuring is the intended way to omit them from a copy.
      '@typescript-eslint/no-unused-vars': ['error', {ignoreRestSiblings: true}],
      '@typescript-eslint/no-confusing-void-expression': 'off',
    },
  },
  {
    // Spec 07 R1: concrete packages belong behind the registry; coding/ is a shared role coordinator.
    files: ['runtime/src/**/*.ts'],
    ignores: ['runtime/src/executors/**', 'runtime/src/composition/production-composition.ts'],
    rules: {
      'no-restricted-syntax': ['error', {
        selector: 'ImportExpression[source.value=/executors\\/.+\\//]:not([source.value=/executors\\/coding\\//])',
        message: 'load concrete executor packages through the registry; host authority belongs to production-composition.ts',
      }],
      'no-restricted-imports': ['error', {
        patterns: [{
          group: ['**/executors/*/**', '!**/executors/coding/**'],
          message: 'import concrete executors through executors/index.js instead of package internals',
        }],
      }],
    },
  },
  {
    files: ['runtime/src/composition/production-composition.ts'],
    rules: {
      'no-restricted-imports': ['error', {patterns: [{
        group: ['**/executors/*/**', '!**/executors/coding/**', '!../executors/codex/host.js'],
        message: 'the composition may load only the dedicated Codex host entry',
      }]}],
      'no-restricted-syntax': ['error', {
        selector: 'ImportExpression[source.value=/executors\\/.+\\//]:not([source.value=/executors\\/coding\\//])[source.value!="../executors/codex/host.js"]',
        message: 'the composition may load only the dedicated Codex host entry',
      }],
    },
  },
  {
    // Spec 07 R3: executor packages never reach into the conversation layer.
    files: ['runtime/src/executors/*/**/*.ts'],
    rules: {
      'no-restricted-imports': ['error', {
        patterns: [{
          group: ['**/realtime/**', '**/desktop*', '**/desktop/**', '**/composition/**', '**/*-assembly*'],
          message: 'executor packages must not import realtime/, desktop*, or assemblies; depend on ports.ts',
        }],
      }],
    },
  },
  {
    files: ['runtime/{eval,test}/**/*.ts'],
    rules: {
      // node:test owns the returned registration promise.
      '@typescript-eslint/no-floating-promises': 'off',
      // Test doubles implement async ports without awaiting, stub callbacks with empty bodies and read
      // loosely typed JSON payloads; the assertions, not the types, are what a test checks.
      '@typescript-eslint/require-await': 'off',
      '@typescript-eslint/no-empty-function': 'off',
      '@typescript-eslint/no-explicit-any': 'off',
      '@typescript-eslint/no-unsafe-member-access': 'off',
      '@typescript-eslint/no-unsafe-assignment': 'off',
      '@typescript-eslint/no-unsafe-argument': 'off',
      '@typescript-eslint/no-unsafe-return': 'off',
      '@typescript-eslint/no-unsafe-call': 'off',
    },
  },
)
