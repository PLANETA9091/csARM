#include <stdio.h>
#include "vscript/ivscript.h"

class CScriptBase
{
public:
	virtual ~CScriptBase() {}
	virtual int FirstVirtual() { return 1; }
	virtual int SecondVirtual( int value ) { return value + 2; }
	int NonVirtual() { return 3; }
};

class CScriptDerived : public CScriptBase
{
public:
	virtual int FirstVirtual() { return 10; }
	virtual int SecondVirtual( int value ) { return value + 20; }
};

static int FreeFunction()
{
	return 4;
}

static int g_nFailures = 0;

static void Check( const char *pName, const ScriptFunctionBinding_t &binding, void *pObject, ScriptVariant_t *pArguments, int nArguments, int nExpected )
{
	ScriptVariant_t result;
	bool bCalled = binding.m_pfnBinding( binding.m_pFunction, pObject, pArguments, nArguments, &result );
	bool bPassed = bCalled && result.m_type == FIELD_INTEGER && result.m_int == nExpected;
	printf( "%s  %s: got %d, expected %d\n", bPassed ? "PASS" : "FAIL", pName, result.m_int, nExpected );
	if ( !bPassed )
	{
		g_nFailures++;
	}
}

int main()
{
	CScriptBase base;
	CScriptDerived derived;
	ScriptVariant_t argument( 5 );

	ScriptFunctionBinding_t first;
	ScriptInitMemberFunctionBinding_( &first, CScriptBase, FirstVirtual, "FirstVirtual" );
	Check( "calls a virtual function", first, &base, NULL, 0, 1 );
	Check( "calls the override of a virtual function", first, &derived, NULL, 0, 10 );

	ScriptFunctionBinding_t second;
	ScriptInitMemberFunctionBinding_( &second, CScriptBase, SecondVirtual, "SecondVirtual" );
	Check( "calls a virtual function with an argument", second, &base, &argument, 1, 7 );
	Check( "calls the override of a virtual function with an argument", second, &derived, &argument, 1, 25 );

	ScriptFunctionBinding_t nonVirtual;
	ScriptInitMemberFunctionBinding_( &nonVirtual, CScriptBase, NonVirtual, "NonVirtual" );
	Check( "calls a non-virtual function", nonVirtual, &derived, NULL, 0, 3 );

	ScriptFunctionBinding_t freeFunction;
	ScriptInitFunctionBindingNamed( &freeFunction, FreeFunction, "FreeFunction" );
	Check( "calls a free function", freeFunction, NULL, NULL, 0, 4 );

	printf( "%d failed\n", g_nFailures );
	return g_nFailures ? 1 : 0;
}
