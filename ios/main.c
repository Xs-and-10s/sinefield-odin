// The whole app is the Odin static library (libsinefield.a). This file only
// exists because an Xcode app target needs a C `main`.
extern int sinefield_main(int argc, char *argv[]);

int main(int argc, char *argv[]) {
    return sinefield_main(argc, argv);
}
