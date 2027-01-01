#ifndef WC_OBJC_RUNTIME_STUB_H
#define WC_OBJC_RUNTIME_STUB_H

typedef struct objc_object *id;
typedef struct objc_selector *SEL;
typedef struct objc_class *Class;
typedef struct objc_method *Method;

#ifndef nil
#define nil ((id)0)
#endif

Class objc_getClass(const char *name);
SEL sel_registerName(const char *name);
Method class_getInstanceMethod(Class cls, SEL sel);
void method_setImplementation(Method method, void *imp);

#endif
