/* Save every visible top-level window of the running Wine session as a BMP.
 *
 * Runs inside the same prefix as the program under test, so it needs no macOS
 * screen-recording permission. WM_PRINT captures do not include Metal layers:
 * a black bitmap cannot establish whether the Mac displayed rendered frames.
 *
 * Usage: capture-windows.exe <output directory>
 * Prints one line per window: handle, size, title, class, file, non-black pixel share. */
#include <windows.h>
#include <stdio.h>

static const WCHAR *out_dir;
static int count;

static BOOL CALLBACK capture_dialog_text( HWND hwnd, LPARAM unused )
{
    WCHAR text[512] = {0}, class_name[128] = {0};
    GetClassNameW( hwnd, class_name, ARRAYSIZE(class_name) );
    /* Read labels and buttons only, never editable fields such as passwords. */
    if (lstrcmpiW( class_name, L"Static" ) && lstrcmpiW( class_name, L"Button" )) return TRUE;
    GetWindowTextW( hwnd, text, ARRAYSIZE(text) );
    if (text[0]) printf( "dialog control=%p class=\"%ls\" text=\"%ls\"\n", hwnd, class_name, text );
    return TRUE;
}

static BOOL CALLBACK capture( HWND hwnd, LPARAM unused )
{
    WCHAR title[128] = {0}, class_name[128] = {0}, path[MAX_PATH];
    BITMAPINFOHEADER info = { sizeof(info) };
    BITMAPFILEHEADER file = { 0x4d42 };
    RECT rect;
    HDC screen, mem;
    HBITMAP bitmap;
    BYTE *pixels;
    DWORD size, written, lit = 0, i;
    int width, height;
    HANDLE out;

    if (!IsWindowVisible( hwnd ))
    {
        GetClassNameW( hwnd, class_name, ARRAYSIZE(class_name) );
        if (!lstrcmpW( class_name, L"#32770" ))
        {
            GetWindowTextW( hwnd, title, ARRAYSIZE(title) );
            printf( "hidden dialog %p title=\"%ls\"\n", hwnd, title );
            EnumChildWindows( hwnd, capture_dialog_text, 0 );
        }
        return TRUE;
    }
    if (!GetWindowRect( hwnd, &rect )) return TRUE;
    width = rect.right - rect.left;
    height = rect.bottom - rect.top;
    if (width < 64 || height < 64) return TRUE;
    GetWindowTextW( hwnd, title, ARRAYSIZE(title) );
    GetClassNameW( hwnd, class_name, ARRAYSIZE(class_name) );
    printf( "visible window %p %dx%d title=\"%ls\" class=\"%ls\"\n", hwnd, width, height, title, class_name );
    /* Emit labels before the synchronous paint call, which may stall. */
    if (!lstrcmpW( class_name, L"#32770" )) EnumChildWindows( hwnd, capture_dialog_text, 0 );

    info.biWidth = width;
    info.biHeight = -height;  /* top-down */
    info.biPlanes = 1;
    info.biBitCount = 32;
    screen = GetDC( NULL );
    mem = CreateCompatibleDC( screen );
    bitmap = CreateDIBSection( screen, (BITMAPINFO *)&info, DIB_RGB_COLORS, (void **)&pixels, NULL, 0 );
    if (!screen || !mem || !bitmap || !pixels)
    {
        printf( "capture allocation failed for window %p\n", hwnd );
        if (mem) DeleteDC( mem );
        if (bitmap) DeleteObject( bitmap );
        if (screen) ReleaseDC( NULL, screen );
        return TRUE;
    }
    SelectObject( mem, bitmap );
    if (!PrintWindow( hwnd, mem, 2 /* PW_RENDERFULLCONTENT */ ))
        BitBlt( mem, 0, 0, width, height, screen, rect.left, rect.top, SRCCOPY );
    GdiFlush();

    size = width * height * 4;
    for (i = 0; i < size; i += 4) if (pixels[i] | pixels[i + 1] | pixels[i + 2]) lit++;

    swprintf( path, MAX_PATH, L"%ls\\window-%d.bmp", out_dir, count++ );
    file.bfOffBits = sizeof(file) + sizeof(info);
    file.bfSize = file.bfOffBits + size;
    out = CreateFileW( path, GENERIC_WRITE, 0, NULL, CREATE_ALWAYS, 0, NULL );
    if (out != INVALID_HANDLE_VALUE)
    {
        WriteFile( out, &file, sizeof(file), &written, NULL );
        WriteFile( out, &info, sizeof(info), &written, NULL );
        WriteFile( out, pixels, size, &written, NULL );
        CloseHandle( out );
    }
    printf( "window %p %dx%d title=\"%ls\" class=\"%ls\" file=%ls nonblack=%.1f%%\n", hwnd, width, height,
            title, class_name, path, 100.0 * lit / (width * height) );

    DeleteDC( mem );
    DeleteObject( bitmap );
    ReleaseDC( NULL, screen );
    return TRUE;
}

int wmain( int argc, WCHAR **argv )
{
    if (argc < 2) return 2;
    setvbuf( stdout, NULL, _IONBF, 0 );
    out_dir = argv[1];
    EnumWindows( capture, 0 );
    printf( "captured %d windows\n", count );
    return count ? 0 : 1;
}
