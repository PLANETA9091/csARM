/* csARM — filesystem glue for the STANDALONE filesystem_init consumers.
 *
 * public/filesystem_init.cpp is compiled into appframework AND launcher AND
 * vgui; its FileSystem_LoadSearchPaths() calls
 * FileSystem_UpdateAddonSearchPaths(), whose only real implementation lives
 * in the ENGINE (engine/filesystem_engine.cpp).  The appframework/vgui
 * modules don't link the engine, so they get this no-op: addon/workshop
 * search paths don't exist on Android.
 * (Do not add this object to libengine — it defines the real one.)
 */
class IFileSystem;

void FileSystem_UpdateAddonSearchPaths(IFileSystem *pFileSystem) { (void)pFileSystem; }

/* vconfig.cpp implements GetVConfigRegistrySetting only under _WIN32 (Windows
 * registry); the matsys_controls build references it unconditionally.  There
 * is no registry on Android — report "setting absent". */
bool GetVConfigRegistrySetting(const char *pName, char *pReturn, int size)
{ (void)pName; (void)pReturn; (void)size; return false; }

/* csARM r374: symbolized backtrace for the NULL-file-handle read loop that
 * blocks Host_NewGame (run 373: 888MB of "Tried to Read/Seek NULL file
 * handle!" spam, no frames after NewGame, world black under the overlay).
 * Same _Unwind_Backtrace + dladdr pattern as glue_exit.cpp (bionic has no
 * backtrace() at API 30; _Unwind_* resolve via C++ exception plumbing). */
#include <dlfcn.h>
#include <unwind.h>
#include <android/log.h>

struct FsBtCtx { void **frames; int max; int n; };

static _Unwind_Reason_Code fs_bt_cb( struct _Unwind_Context *ctx, void *data )
{
	FsBtCtx *c = (FsBtCtx *)data;
	if ( c->n >= c->max )
		return _URC_END_OF_STACK;
	c->frames[ c->n++ ] = (void *)_Unwind_GetIP( ctx );
	return _URC_NO_REASON;
}

void csarm_fs_null_bt( int tag )  // C++ linkage (called via block-scope decl)
{
	static int s_nCalls[2] = { 0, 0 };
	int n = ++s_nCalls[ tag & 1 ];
	if ( n > 6 && ( n % 100000 ) != 0 )
		return;
	void *bt[16];
	FsBtCtx ctx = { bt, 16, 0 };
	_Unwind_Backtrace( fs_bt_cb, &ctx );
	__android_log_print( ANDROID_LOG_ERROR, "CSARM_FSDIAG",
		"null-handle #%d tag=%d depth=%d", n, tag, ctx.n );
	for ( int i = 0; i < ctx.n; i++ )
	{
		Dl_info info;
		if ( dladdr( bt[i], &info ) && info.dli_fname )
			__android_log_print( ANDROID_LOG_ERROR, "CSARM_FSDIAG",
				"BT %02d %s+%lx", i, info.dli_fname,
				(unsigned long)( (char *)bt[i] - (char *)info.dli_fbase ) );
		else
			__android_log_print( ANDROID_LOG_ERROR, "CSARM_FSDIAG",
				"BT %02d %p", i, bt[i] );
	}
}

/* csARM r377: log the VPK chunk path on successful/failed open.  Run 376
 * proved the NULL-handle storm comes from CPackedStore::GetFileHandle whose
 * chunk Open() fails (m_nFileNumber stays -1, every ReadData retries).
 * The path tells us whether the base name or the search path is wrong. */
#include <string.h>

// tier0 console spew (engine console -> engine_console.log)
extern "C" void Warning( const char *pMsg, ... );

void csarm_log_path( const char *what, const char *path, int num )
{
	static int s_nFails = 0;
	int isFail = ( what != NULL && strstr( what, "fail" ) != NULL );
	if ( isFail )
	{
		int n = ++s_nFails;
		if ( n > 10 && ( n % 100000 ) != 0 )
			return;
	}
	__android_log_print( ANDROID_LOG_ERROR, "CSARM_FSDIAG",
		"%s path='%s' file#%d", what, path ? path : "(null)", num );
	/* csARM r380: the logcat main ring buffer floods during the r374 storm
	 * and drops every diagnostic after the first six; the engine console
	 * (engine_console.log, collected by CI) survives.  tier0 exports the
	 * C symbol Warning() (verified with nm on libtier0.so). */
	Warning( "CSARM_FSDIAG %s path='%s' file#%d", what, path ? path : "(null)", num );
	if ( isFail )
	{
		/* symbolized backtrace on the failure path (r374 machinery) */
		csarm_fs_null_bt( 2 );
	}
}
